import CoreGraphics
import CoreVideo
import E2ETestSupport
import ERideCore
import ERideDomain
import ERideNavigation
import ERidePreviewServer
import ERideRadio
import ERideRendering
import Foundation
import Network
import PluginControllerLingbo
import PluginDisplayNinebot
import PluginVehicleNinebot
import XCTest

final class Tier4RealWorldSystemsDisplayTests: XCTestCase {

    private static func pumpNWStream(_ conn: NWConnection, into box: LockedBox<Data>) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, _ in
            if let data, !data.isEmpty {
                box.withValue { $0.append(data) }
            }
            if !isComplete {
                pumpNWStream(conn, into: box)
            }
        }
    }

    // MARK: - E2E_T4_06 (F10, F13, F32)

    func test_E2E_T4_06_NinebotIsolated0x5CPairingWizardLifecycle() async throws {
        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger(maxCount: 300)

        let nbID = UUID()
        let btName = "Ninebot_Wizard_T4"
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
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: nbID, name: btName, rssi: -46, advertisedServiceUUIDs: services, localName: btName))
        broker.setDiscoveredServices(services, for: nbID)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: nbID)

        let sn = Data("N2GTC2409PAIR1".utf8)
        let authParam = Data((0x30..<0x40))
        let responder = SimulatedNinebotVehicleResponder(broker: broker, btName: btName, sn: sn, authParam: authParam)
        responder.pairingBehavior = .requirePButton
        responder.start(pollInterval: 0.005)
        defer { responder.stop() }

        let profile = VehicleProfile.template(name: "Wizard Bike", vehiclePluginID: NinebotTelemetrySession.pluginID)

        // 1. Isolated NinebotPairingSession: 0x5B -> 0x5C (wait for P-button) -> 0x5D -> persist
        let pairing = NinebotPairingSession(broker: broker, secretStore: secretStore, logger: logger)
        try await pairing.connect(deviceID: nbID, scanName: btName)
        let precomm = try await pairing.probePrecomm(key1: btName, channel: .nordic, bleBoardAddr: 0x04)
        XCTAssertEqual(precomm.authParam, authParam)
        XCTAssertEqual(precomm.sn, sn)

        let newPwdHex = NinebotPairingSession.generateRandomPasswordHex()
        let newPwdData = try XCTUnwrap(NinebotHex.decode(newPwdHex))
        let pButtonPressed = LockedBox(false)

        let step = try await pairing.pairNewPassword(
            profileID: profile.id,
            key1: btName,
            newPwd: newPwdData,
            channel: .nordic,
            bleBoardAddr: 0x04,
            userConfirmed: true,
            secretStore: secretStore,
            logger: logger,
            pollIntervalSeconds: 0.05,
            overallTimeoutSeconds: 5.0,
            onReadyForPButton: {
                pButtonPressed.set(true)
                responder.pressPButton()
            }
        )
        XCTAssertTrue(pButtonPressed.get())
        XCTAssertEqual(step.idx, 1)

        // 2. Teardown pairing session & confirm lease released
        pairing.release()
        let released = await AsyncPoller.waitUntil(timeout: 4.0) { broker.leaseHolder(for: nbID) == nil }
        XCTAssertTrue(released)

        // 3. Verify AppLogger redacted all sensitive pairing fields
        let savedCred = try XCTUnwrap(NinebotPairingSession.loadCredential(profileID: profile.id, secretStore: secretStore).value)
        XCTAssertEqual(savedCred.pwdHex.lowercased(), newPwdHex.lowercased())
        logger.log("Diagnostic dump: pwd=\(savedCred.pwdHex) sn=\(savedCred.snHex) auth=\(savedCred.authParamHex)", category: "PAIR")
        let logText = logger.exportText()
        XCTAssertFalse(logText.localizedCaseInsensitiveContains(savedCred.pwdHex))
        XCTAssertFalse(logText.localizedCaseInsensitiveContains(savedCred.snHex))
        XCTAssertFalse(logText.localizedCaseInsensitiveContains(savedCred.authParamHex))
        XCTAssertTrue(logText.contains("[REDACTED_KEY]") || logText.contains("[REDACTED]"))

        // 4. Operational NinebotTelemetrySession connects cleanly with persisted credential
        var nbConfig = NinebotVehicleConfig.preset(.twoWheeler)
        nbConfig.boundPeripheralID = nbID
        let session = NinebotTelemetrySession(config: nbConfig)
        session.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        defer { session.stop() }

        let authed = await AsyncPoller.waitUntil(timeout: 6.0) { session.isAuthenticated }
        XCTAssertTrue(authed)
    }

    // MARK: - E2E_T4_07 (F17, F26, F27, F28, F29, F32, F33)

    func test_E2E_T4_07_StockNinebotWith43And7InchDisplaySwitching() async throws {
        // 1. LocalNetworkMonitor -> NinebotDisplayPlugin.matchesNetworkContext across subnets
        let hotspot5in = LocalNetworkMonitor(probe: {
            NetworkInterfaceProbeResult(wifiIP: "192.168.1.42", fallbackIP: nil, allIPv4Addresses: ["192.168.1.42"])
        }).refreshNowSync()
        let hotspot43in = LocalNetworkMonitor(probe: {
            NetworkInterfaceProbeResult(wifiIP: "192.168.169.8", fallbackIP: nil, allIPv4Addresses: ["192.168.169.8"])
        }).refreshNowSync()
        let hotspot7in = LocalNetworkMonitor(probe: {
            NetworkInterfaceProbeResult(wifiIP: "192.168.49.10", fallbackIP: nil, allIPv4Addresses: ["192.168.49.10"])
        }).refreshNowSync()
        let cellularOnly = LocalNetworkMonitor(probe: {
            NetworkInterfaceProbeResult(wifiIP: nil, fallbackIP: nil, allIPv4Addresses: [])
        }, initialHasCellular: true).refreshNowSync()

        let displayPlugin = NinebotDisplayPlugin(config: NinebotDisplayConfig(model: .fiveInch, targetIPOverride: "127.0.0.1", allowReusePort: true))
        XCTAssertTrue(displayPlugin.matchesNetworkContext(hotspot5in))
        XCTAssertTrue(displayPlugin.matchesNetworkContext(hotspot43in))
        XCTAssertTrue(displayPlugin.matchesNetworkContext(hotspot7in))
        XCTAssertFalse(displayPlugin.matchesNetworkContext(cellularOnly))
        XCTAssertEqual(NinebotDisplayPlugin.suggestedTargetIP(for: hotspot43in), "192.168.169.1")
        XCTAssertEqual(NinebotDisplayPlugin.suggestedTargetIP(for: hotspot7in), "192.168.49.1")
        XCTAssertEqual(NinebotDisplayPlugin.suggestedTargetIP(for: hotspot5in), "192.168.1.1")

        // 2. Dynamic CVPixelBufferPool & rendering across 5" (848x480), 4.3" (480x272), 7" (1024x600)
        let renderer = DashboardRenderer()
        let nav = NavigationHUDState(
            status: .navigating,
            simpleMode: true,
            destinationName: "人民广场",
            maneuver: .turnLeft,
            nextRoadName: "南京西路",
            instruction: "前方左转",
            distanceToManeuverMeters: 80,
            remainingDistanceMeters: 900,
            remainingDurationSeconds: 180
        )
        let snap = UnifiedRideSnapshot(
            speedKmh: 26.5,
            powerWatts: 480.0,
            batteryPercent: 81.0,
            batteryVoltageVolts: 52.4,
            navigation: nav
        )
        let signals = RenderSignals(snapshot: snap, maxSpeedScale: 60, maxPowerWatts: 1500, nowUptime: 50.0)

        // Switch 1: 5-inch H.264/UDP
        let cfg5 = NinebotDisplayConfig(model: .fiveInch, targetIPOverride: "127.0.0.1", targetFPS: 15, allowReusePort: true)
        displayPlugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: NinebotDashboardModel.fiveInch.screenProfile,
            targetFPS: 15,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: cfg5.encodedData()
        ))
        let running5 = await AsyncPoller.waitUntil(timeout: 5.0) { displayPlugin.currentStats.isRunning }
        XCTAssertTrue(running5)
        XCTAssertEqual(displayPlugin.currentScreenProfile.width, 848)
        XCTAssertEqual(displayPlugin.currentScreenProfile.height, 480)
        let frame5 = try XCTUnwrap(renderer.renderFrame(themeID: "navhud", signals: signals, screenProfile: displayPlugin.currentScreenProfile))
        displayPlugin.submitFrame(frame5)
        let sent5 = await AsyncPoller.waitUntil(timeout: 5.0) { displayPlugin.currentStats.framesSent >= 1 }
        XCTAssertTrue(sent5, "5-inch H.264/UDP stream should encode and send frames")
        displayPlugin.stop()
        let stopped5 = await AsyncPoller.waitUntil(timeout: 4.0) { !displayPlugin.currentStats.isRunning }
        XCTAssertTrue(stopped5)

        // Switch 2: 4.3-inch JPEG/RTP
        let cfg43 = NinebotDisplayConfig(model: .fourThreeInch, targetIPOverride: "127.0.0.1", targetFPS: 10, allowReusePort: true)
        displayPlugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: NinebotDashboardModel.fourThreeInch.screenProfile,
            targetFPS: 10,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: cfg43.encodedData()
        ))
        let running43 = await AsyncPoller.waitUntil(timeout: 5.0) { displayPlugin.currentStats.isRunning }
        XCTAssertTrue(running43)
        XCTAssertEqual(displayPlugin.currentScreenProfile.width, 480)
        XCTAssertEqual(displayPlugin.currentScreenProfile.height, 272)
        let frame43 = try XCTUnwrap(renderer.renderFrame(themeID: "navhud", signals: signals, screenProfile: displayPlugin.currentScreenProfile))
        displayPlugin.submitFrame(frame43)
        let sent43 = await AsyncPoller.waitUntil(timeout: 5.0) { displayPlugin.currentStats.framesSent >= 1 }
        XCTAssertTrue(sent43, "4.3-inch JPEG/RTP stream should encode and send frames")
        displayPlugin.stop()
        let stopped43 = await AsyncPoller.waitUntil(timeout: 4.0) { !displayPlugin.currentStats.isRunning }
        XCTAssertTrue(stopped43)

        // Switch 3: 7-inch H.264/KCP (CKCP)
        let cfg7 = NinebotDisplayConfig(model: .sevenInch, targetIPOverride: "127.0.0.1", targetFPS: 25, allowReusePort: true)
        displayPlugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: NinebotDashboardModel.sevenInch.screenProfile,
            targetFPS: 25,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: cfg7.encodedData()
        ))
        let running7 = await AsyncPoller.waitUntil(timeout: 5.0) { displayPlugin.currentStats.isRunning }
        XCTAssertTrue(running7)
        XCTAssertEqual(displayPlugin.currentScreenProfile.width, 1024)
        XCTAssertEqual(displayPlugin.currentScreenProfile.height, 600)
        let frame7 = try XCTUnwrap(renderer.renderFrame(themeID: "navhud", signals: signals, screenProfile: displayPlugin.currentScreenProfile))
        XCTAssertEqual(frame7.width, 1024)
        XCTAssertEqual(frame7.height, 600)
        displayPlugin.stop()
        let stopped7 = await AsyncPoller.waitUntil(timeout: 4.0) { !displayPlugin.currentStats.isRunning }
        XCTAssertTrue(stopped7)

        // Verify 7-inch KCP video transport (CKCP) packet framing over ephemeral UDP socket
        let kcpSocket = try NinebotUDPSocket(localIP: "127.0.0.1", localPort: 0, remoteIP: "127.0.0.1", remotePort: 5012, allowReusePort: true)
        defer { kcpSocket.close() }
        let kcp = try NinebotKCPVideo(socket: kcpSocket, conversation: 0x12345678)
        XCTAssertTrue(kcp.canAcceptFrame)
        let h264Packets = NinebotH264Packetizer().packets(
            for: Data([0x00, 0x00, 0x00, 0x01, 0x65, 0x88, 0x84]),
            timestampMilliseconds: 1000,
            isKeyframe: true
        )
        XCTAssertTrue(try kcp.enqueueFrame(h264Packets))
        XCTAssertGreaterThan(kcp.pendingSegmentsCount, 0)
    }

    // MARK: - E2E_T4_08 (F12, F13, F25, F27, F28, F30)

    func test_E2E_T4_08_HTTPPreviewRemoteSessionAndSecurityAudit() async throws {
        let suiteName = "e2e.t4.08.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = AppPreferencesStore(defaults: defaults)
        let logger = AppLogger(maxCount: 200)
        let demo = DemoRideSimulator(startUptime: 10.0)
        let renderer = DashboardRenderer()

        let rawSecret = "SUPER_SECRET_HTTP_AUDIT_99"
        logger.registerSecret(rawSecret)
        logger.log("Remote preview started with key=\(rawSecret)", category: "PREVIEW")

        let server = HTTPPreviewServer()
        let readyPort = LockedBox<UInt16>(0)
        let currentTheme = LockedBox(prefs.selectedThemeID)
        let demoFlag = LockedBox(prefs.demoModeEnabled)

        server.onReadyPort = { readyPort.set($0) }
        server.onSelectTheme = { themeID in
            let canonical = ThemeRegistry.canonicalID(themeID)
            prefs.selectedThemeID = canonical
            currentTheme.set(canonical)
        }
        server.onToggleDemo = { enabled in
            prefs.demoModeEnabled = enabled
            demoFlag.set(enabled)
        }
        server.logsProvider = { logger.exportText() }
        server.statusProvider = {
            HTTPPreviewServer.StatusPayload(
                theme: currentTheme.get(),
                themeName: ThemeRegistry.resolvedDescriptor(forID: currentTheme.get()).displayName,
                demoMode: demoFlag.get(),
                speedKmh: 38.0,
                rpm: 610,
                powerWatts: 1120.0,
                voltage: 74.0,
                current: 15.1,
                batteryPercent: 84.0,
                ecuTempC: 32,
                motorTempC: 44,
                source: "Demo",
                bleStatus: "connected",
                streamStatus: "active",
                dashboardConnected: true,
                rttMs: 8.5,
                streamFPS: 30,
                circumferenceMeters: 0.8286
            )
        }

        server.start(port: 0)
        defer { server.stop() }

        let bound = await AsyncPoller.waitUntil(timeout: 5.0) { readyPort.get() > 0 }
        XCTAssertTrue(bound)
        let port = readyPort.get()

        // 1. HTML embedded token & security gates (GET mutation -> 405, bad token -> 403)
        let htmlResp = try await HTTPClientHelper.get(port: port, path: "/")
        XCTAssertEqual(htmlResp.statusCode, 200)
        let token = try XCTUnwrap(HTTPClientHelper.extractSessionToken(fromHTML: htmlResp.bodyString ?? ""))

        let getMutate = try await HTTPClientHelper.get(port: port, path: "/api/theme?name=cyber")
        XCTAssertEqual(getMutate.statusCode, 405)

        let badTokenPost = try await HTTPClientHelper.post(port: port, path: "/api/theme?name=cyber", token: "wrong-token")
        XCTAssertEqual(badTokenPost.statusCode, 403)

        // 2. Authenticated POST cycling all 11 themes + toggling demo + rendering /frame.jpg
        XCTAssertEqual(ThemeRegistry.allDescriptors.count, 11)
        let postDemo = try await HTTPClientHelper.post(port: port, path: "/api/demo?enabled=1", token: token)
        XCTAssertEqual(postDemo.statusCode, 200)

        for desc in ThemeRegistry.allDescriptors {
            let r = try await HTTPClientHelper.post(port: port, path: "/api/theme?name=\(desc.id)", token: token)
            XCTAssertEqual(r.statusCode, 200)
        }
        let lastThemeID = ThemeRegistry.allDescriptors.last!.id
        let converged = await AsyncPoller.waitUntil(timeout: 5.0) {
            currentTheme.get() == lastThemeID && demoFlag.get() == true
        }
        XCTAssertTrue(converged)

        let snap = demo.nextSnapshot(nowUptime: 16.0, profile: nil)
        let img = try XCTUnwrap(renderer.renderCGImage(
            themeID: currentTheme.get(),
            signals: RenderSignals(snapshot: snap, nowUptime: 16.0),
            screenProfile: DashScreenProfiles.standard848x480
        ))
        let jpeg = try XCTUnwrap(DashboardRenderer.encodeJPEG(img, quality: 0.8))
        server.updateFrameJPEG(jpeg)

        let frameResp = try await HTTPClientHelper.get(port: port, path: "/frame.jpg")
        XCTAssertEqual(frameResp.statusCode, 200)
        XCTAssertEqual(Array(frameResp.body.prefix(2)), [0xFF, 0xD8])

        // 3. Concurrent MJPEG /stream + hasActiveStreamClients (verify raw multipart/x-mixed-replace + JPEG over NWConnection and active client count)
        let mjpegConn = try HTTPClientHelper.openMJPEGStream(port: port, path: "/stream")
        defer { mjpegConn.close() }

        let rawStreamBytes = LockedBox(Data())
        let nwConn = NWConnection(host: .ipv4(IPv4Address("127.0.0.1")!), port: NWEndpoint.Port(rawValue: port)!, using: .tcp)
        defer { nwConn.cancel() }
        nwConn.stateUpdateHandler = { state in
            if case .ready = state {
                let req = Data("GET /stream HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: close\r\n\r\n".utf8)
                nwConn.send(content: req, completion: .contentProcessed { _ in
                    Self.pumpNWStream(nwConn, into: rawStreamBytes)
                })
            }
        }
        nwConn.start(queue: DispatchQueue(label: "e2e.t4.08.mjpeg"))

        let streamClientActive = await AsyncPoller.waitUntil(timeout: 5.0) {
            server.updateFrameJPEG(jpeg)
            let bytes = rawStreamBytes.get()
            let text = String(decoding: bytes.prefix(256), as: UTF8.self)
            return server.hasActiveStreamClients
                && text.contains("multipart/x-mixed-replace; boundary=erideframe")
                && bytes.range(of: Data([0xFF, 0xD8])) != nil
                && bytes.range(of: Data([0xFF, 0xD9])) != nil
        }
        XCTAssertTrue(streamClientActive)

        // Exercise MJPEGStreamConnection.waitForChunk(timeout:) on the live /stream connection
        server.updateFrameJPEG(jpeg)
        let mjpegChunk = try await mjpegConn.waitForChunk(timeout: 5.0)
        let mjpegSOI = try XCTUnwrap(mjpegChunk.range(of: Data([0xFF, 0xD8])))
        let mjpegEOI = try XCTUnwrap(mjpegChunk.range(of: Data([0xFF, 0xD9]), options: .backwards))
        XCTAssertLessThan(mjpegSOI.lowerBound, mjpegEOI.lowerBound)
        XCTAssertEqual(Data(mjpegChunk[mjpegSOI.lowerBound..<mjpegEOI.upperBound]), jpeg)

        nwConn.cancel()
        mjpegConn.close()
        let streamDrained = await AsyncPoller.waitUntil(timeout: 2.0) {
            server.updateFrameJPEG(jpeg)
            return !server.hasActiveStreamClients
        }
        XCTAssertTrue(streamDrained)

        // Also exercise HTTPClientHelper.readMJPEGChunk(port:path:timeout:) on a fresh /stream connection
        server.updateFrameJPEG(jpeg)
        let oneshotChunk = try await HTTPClientHelper.readMJPEGChunk(port: port, path: "/stream", timeout: 5.0)
        let oneshotSOI = try XCTUnwrap(oneshotChunk.range(of: Data([0xFF, 0xD8])))
        let oneshotEOI = try XCTUnwrap(oneshotChunk.range(of: Data([0xFF, 0xD9]), options: .backwards))
        XCTAssertLessThan(oneshotSOI.lowerBound, oneshotEOI.lowerBound)
        XCTAssertEqual(Data(oneshotChunk[oneshotSOI.lowerBound..<oneshotEOI.upperBound]), jpeg)

        // 4. /api/logs redaction verification
        let logsResp = try await HTTPClientHelper.get(port: port, path: "/api/logs")
        XCTAssertEqual(logsResp.statusCode, 200)
        let logBody = logsResp.bodyString ?? ""
        XCTAssertFalse(logBody.contains(rawSecret))
        XCTAssertTrue(logBody.contains("[REDACTED_KEY]"))
    }

    // MARK: - E2E_T4_09 (F18, F19, F20, F22, F24, F31)

    func test_E2E_T4_09_AlwaysPoweredControllerAndCalibrationSession() async throws {
        let broker = MockBLERadioBroker()
        let ctrlID = UUID()
        let services = [LingboProtocol.serviceUUIDString]
        let chars: [String: [String]] = [
            LingboProtocol.serviceUUIDString: [
                LingboProtocol.notifyUUIDString,
                LingboProtocol.writeUUIDString,
                LingboProtocol.authCharacteristicUUIDString,
            ]
        ]
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: ctrlID, name: "LBMC_AlwaysOn", rssi: -44, advertisedServiceUUIDs: services, localName: "LBMC_AlwaysOn"))
        broker.setDiscoveredServices(services, for: ctrlID)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: ctrlID)

        let lbConfig = LingboVehicleConfig(adaptivePollingEnabled: true, manualPollIntervalMs: 100, isAlwaysPowered: true)
        var configs: [String: Data] = [:]
        if let d = lbConfig.encodedData() { configs[LingboControllerDriver.pluginID] = d }

        var profile = VehicleProfile.template(
            name: "AlwaysOn Calibrator Bike",
            controllerPluginID: LingboControllerDriver.pluginID,
            batteryPack: BatteryPackSpec(platform: .v72, chemistry: .ncm, capacityAh: 35.0, baseWhPerKm: 28.0),
            calibration: CalibrationSpec(circumferenceMeters: 0.8286, previousCircumferenceMeters: 0.8286),
            autoRide: AutoRidePolicy(
                enabled: true,
                promotionMinSpeedKmh: 5.0,
                promotionSpeedDurationSec: 1.5,
                promotionMinPowerWatts: 150.0,
                promotionPowerDurationSec: 1.5,
                archiveMinDistanceKm: 0.01,
                archiveMinActiveSeconds: 3.0,
                allowMotionDerivedPowerEvidence: true
            ),
            pluginConfigs: configs
        )

        let idleFrame = SimulatedLingboPeripheralResponder.makeFOCMonitorFrame(rpm: 0, vdc: 76.0, idc: 0.0)
        let activeFrame = SimulatedLingboPeripheralResponder.makeFOCMonitorFrame(rpm: 700, vdc: 76.0, idc: 16.0)
        let responder = SimulatedLingboPeripheralResponder(broker: broker, focFrames: [idleFrame])
        responder.start(pollInterval: 0.005)
        defer { responder.stop() }

        let driver = LingboControllerDriver(config: lbConfig, circumferenceMeters: profile.calibration.circumferenceMeters)
        let client = GenericControllerClient(driver: driver, broker: broker, bindBrokerDiscovery: false)
        client.boundPeripheralID = ctrlID
        client.configure(profile: profile)

        let hub = TelemetryHub()
        let hubBox = LockedBox(hub)
        let lastObs = LockedBox<TelemetryObservation?>(nil)
        client.onObservation = { obs in
            lastObs.set(obs)
            hubBox.value.publish(obs)
        }
        client.start()
        defer { client.stop() }

        // 1. Stationary -> motionDerived .off -> AutoRide remains .idle
        let gotIdle = await AsyncPoller.waitUntil(timeout: 4.0) { lastObs.get() != nil }
        XCTAssertTrue(gotIdle)
        var autoRide = AutoRideSessionController()
        let t0 = ProcessInfo.processInfo.systemUptime
        let snapIdle = hub.produceSnapshot(profile: profile, nowUptime: t0)
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t0,
            policy: profile.autoRide,
            powerEvidences: snapIdle.powerEvidences,
            currentSpeedKmh: snapIdle.snapshot.speedKmh,
            currentPowerWatts: snapIdle.snapshot.powerWatts
        ))
        XCTAssertEqual(autoRide.phase, .idle)

        // 2. Riding -> motionDerived .on -> .armed -> .riding
        responder.setFOCFrames([activeFrame])
        let gotActive = await AsyncPoller.waitUntil(timeout: 4.0) {
            (lastObs.get()?.speedKmh ?? 0) > 15.0 && lastObs.get()?.powerEvidence?.state == .on
        }
        XCTAssertTrue(gotActive)

        let t1 = ProcessInfo.processInfo.systemUptime
        let snap1 = hub.produceSnapshot(profile: profile, nowUptime: t1)
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t1,
            policy: profile.autoRide,
            powerEvidences: snap1.powerEvidences,
            currentSpeedKmh: snap1.snapshot.speedKmh,
            currentPowerWatts: snap1.snapshot.powerWatts
        ))
        XCTAssertEqual(autoRide.phase, .armed)

        // Tick in .armed starts promotion timer; subsequent tick >= 1.5s promotes to .riding
        let t1b = t1 + 0.3
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t1b,
            policy: profile.autoRide,
            powerEvidences: snap1.powerEvidences,
            currentSpeedKmh: snap1.snapshot.speedKmh,
            currentPowerWatts: snap1.snapshot.powerWatts
        ))
        let t2 = t1b + 1.8
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t2,
            policy: profile.autoRide,
            powerEvidences: snap1.powerEvidences,
            currentSpeedKmh: snap1.snapshot.speedKmh,
            currentPowerWatts: snap1.snapshot.powerWatts
        ))
        XCTAssertEqual(autoRide.phase, .riding)

        // 3. GPSSpeedCalibrator session computes ~0.95m tire circumference
        // 700 RPM = 11.6667 rev/s; 0.95m * 11.6667 * 3.6 = 39.9 km/h
        let gpsCal = GPSSpeedCalibrator()
        gpsCal.startRecording(nowUptime: 500.0)
        for i in 0..<8 {
            let u = 500.0 + Double(i) * 1.0
            gpsCal.recordControllerSample(rpm: 700, speedKmh: 34.8, uptime: u)
            gpsCal.recordGPSSample(
                speedKmh: 39.9,
                speedAccuracyMs: 0.4,
                horizontalAccuracyM: 4.0,
                hasValidFix: true,
                coordinate: NavigationGeoPoint(latitude: 31.2300 + Double(i) * 0.0001, longitude: 121.4700),
                uptime: u,
                currentCircumferenceMeters: profile.calibration.circumferenceMeters
            )
        }
        let calResult = try XCTUnwrap(gpsCal.stopAndAnalyze(currentCircumferenceMeters: profile.calibration.circumferenceMeters))
        XCTAssertEqual(calResult.recommendedCircumferenceM, 0.95, accuracy: 0.03)

        // 4. Update profile & reconfigure LingboControllerDriver -> live speed & range update & archive
        let speedBefore = try XCTUnwrap(snap1.snapshot.speedKmh)
        profile.calibration.previousCircumferenceMeters = profile.calibration.circumferenceMeters
        profile.calibration.circumferenceMeters = calResult.recommendedCircumferenceM
        client.configure(profile: profile)

        let speedUpdated = await AsyncPoller.waitUntil(timeout: 4.0) {
            guard let s = lastObs.get()?.speedKmh else { return false }
            return s > speedBefore * 1.10
        }
        XCTAssertTrue(speedUpdated, "Calibrated circumference should increase live controller speed proportionally")

        let recorder = TripRecorder()
        let recBase = ProcessInfo.processInfo.systemUptime
        recorder.beginManualTrip(profile: profile, uptime: recBase)
        for step in 1...4 {
            let u = recBase + Double(step) * 1.0
            if let freshObs = lastObs.get() {
                var refreshed = freshObs
                refreshed.observedUptime = u
                hub.publish(refreshed)
            }
            let s = hub.produceSnapshot(profile: profile, nowUptime: u)
            recorder.recordStep(snapshot: s.snapshot, profile: profile, phase: .riding, allowTripIntegration: true, allowGPSRecording: true, nowUptime: u)
        }
        let archived = recorder.makeArchiveRecord(circumferenceMeters: profile.calibration.circumferenceMeters, profile: profile)
        XCTAssertEqual(archived.record.circumferenceMeters, calResult.recommendedCircumferenceM, accuracy: 0.001)
        XCTAssertGreaterThan(archived.record.distanceKm, 0.01)
    }
}
