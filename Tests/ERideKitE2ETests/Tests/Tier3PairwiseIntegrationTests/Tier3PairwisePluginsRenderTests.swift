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
import PluginControllerLingbo
import PluginDisplayNinebot
import PluginVehicleNinebot
import XCTest

final class Tier3PairwisePluginsRenderTests: XCTestCase {

    private func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeTestImageData(width: Int = 64, height: Int = 64) -> Data? {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.setFillColor(red: 0.9, green: 0.95, blue: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        guard let img = ctx.makeImage() else { return nil }
        return DashboardRenderer.encodeJPEG(img, quality: 0.85)
    }

    // MARK: - E2E_T3_10 (F7, F9, F10, F11, F18)

    func test_E2E_T3_10_MultiVehicleSwitchIsolation_Keychain_Waterfall_WhPerKm() throws {
        let tempDir = try makeTempDir(prefix: "e2e-t3-10")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let profileStore = ProfileStore(baseDirectory: tempDir)
        let historyStore = RideHistoryStore(baseDirectory: tempDir)
        let secretStore = E2EFaultSecretStore()

        let vehicleA = VehicleProfile.template(
            name: "72V Commuter",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            controllerPluginID: LingboControllerDriver.pluginID,
            batteryPack: BatteryPackSpec(platform: .v72, chemistry: .ncm, capacityAh: 40.0, baseWhPerKm: 32.0),
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.controller, .vehicleHead],
                batteryPercentPriority: [.vehicleHead],
                batteryVoltagePriority: [.controller]
            )
        )
        let vehicleB = VehicleProfile.template(
            name: "60V Urban",
            vehiclePluginID: nil,
            controllerPluginID: LingboControllerDriver.pluginID,
            batteryPack: BatteryPackSpec(platform: .v60, chemistry: .lfp, capacityAh: 24.0, baseWhPerKm: 20.0),
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.controller, .phoneSensor],
                batteryPercentPriority: [.controller],
                batteryVoltagePriority: [.controller],
                allowVoltageEstimatedSOCFallback: false
            )
        )

        profileStore.add(vehicleA, activate: true)
        profileStore.add(vehicleB, activate: false)
        XCTAssertEqual(profileStore.activeProfileID, vehicleA.id)

        // Scoped credentials isolated per profileID
        let credA = NinebotCredential(
            snHex: NinebotHex.encode(Data("VEHICLE_A_SN01".utf8)),
            pwdHex: NinebotHex.encode(Data((0x10..<0x20))),
            btName: "NB_VehicleA",
            authParamHex: NinebotHex.encode(Data((0x30..<0x40)))
        )
        let credB = NinebotCredential(
            snHex: NinebotHex.encode(Data("VEHICLE_B_SN02".utf8)),
            pwdHex: NinebotHex.encode(Data((0xA0..<0xB0))),
            btName: "NB_VehicleB",
            authParamHex: NinebotHex.encode(Data((0xC0..<0xD0)))
        )
        try NinebotCredentialStorage.save(credA, profileID: vehicleA.id, secretStore: secretStore)
        try NinebotCredentialStorage.save(credB, profileID: vehicleB.id, secretStore: secretStore)

        let loadedA = NinebotCredentialStorage.load(profileID: vehicleA.id, secretStore: secretStore)
        let loadedB = NinebotCredentialStorage.load(profileID: vehicleB.id, secretStore: secretStore)
        XCTAssertEqual(loadedA.value?.btName, "NB_VehicleA")
        XCTAssertEqual(loadedB.value?.btName, "NB_VehicleB")

        // Isolated ride history & per-profile Wh/km learning
        let now = Date()
        historyStore.append(RideSessionRecord(
            vehicleProfileID: vehicleA.id,
            vehicleNameSnapshot: vehicleA.name,
            startedAt: now.addingTimeInterval(-3600),
            endedAt: now.addingTimeInterval(-3000),
            distanceKm: 5.0,
            durationSec: 600,
            maxSpeedKmh: 52.0,
            avgSpeedKmh: 30.0,
            peakPowerWatts: 2400.0,
            peakRegenWatts: 300.0,
            primaryDomain: .controller,
            hasAuthoritativePowerSource: true,
            netEnergyWh: 175.0,
            avgWhPerKm: 35.0
        ))
        historyStore.append(RideSessionRecord(
            vehicleProfileID: vehicleB.id,
            vehicleNameSnapshot: vehicleB.name,
            startedAt: now.addingTimeInterval(-1800),
            endedAt: now.addingTimeInterval(-1200),
            distanceKm: 4.0,
            durationSec: 600,
            maxSpeedKmh: 38.0,
            avgSpeedKmh: 24.0,
            peakPowerWatts: 1100.0,
            peakRegenWatts: 120.0,
            primaryDomain: .controller,
            hasAuthoritativePowerSource: true,
            netEnergyWh: 72.0,
            avgWhPerKm: 18.0
        ))

        let learnedA = RideHistoryStore.computeLearnedWhPerKm(
            from: historyStore.records,
            forProfileID: vehicleA.id,
            fallbackPrior: vehicleA.batteryPack.baseWhPerKm
        )
        let learnedB = RideHistoryStore.computeLearnedWhPerKm(
            from: historyStore.records,
            forProfileID: vehicleB.id,
            fallbackPrior: vehicleB.batteryPack.baseWhPerKm
        )
        XCTAssertNotNil(learnedA)
        XCTAssertNotNil(learnedB)
        XCTAssertGreaterThan(learnedA?.whPerKm ?? 0, 32.0)
        XCTAssertLessThan(learnedB?.whPerKm ?? 100, 20.0)

        // Waterfall switches cleanly between A and B
        let hub = TelemetryHub()
        let up = ProcessInfo.processInfo.systemUptime
        hub.publish(TelemetryObservation(
            origin: TelemetryOrigin(domain: .vehicleHead, pluginID: NinebotTelemetrySession.pluginID, displayLabel: "九号车机"),
            observedUptime: up,
            batteryPercent: 80.0
        ))
        hub.publish(TelemetryObservation(
            origin: TelemetryOrigin(domain: .controller, pluginID: LingboControllerDriver.pluginID, displayLabel: "凌博 FOC"),
            observedUptime: up,
            speedKmh: 40.0,
            busVoltageVolts: 75.0
        ))

        let wfA = hub.buildWaterfall(profile: profileStore.activeProfile, nowUptime: up)
        XCTAssertEqual(wfA.rows.first(where: { $0.field == .batteryPercent })?.activeDomain, .vehicleHead)

        profileStore.setActiveProfile(id: vehicleB.id)
        let wfB = hub.buildWaterfall(profile: profileStore.activeProfile, nowUptime: up)
        XCTAssertEqual(wfB.rows.first(where: { $0.field == .batteryPercent })?.isLive, false)
        XCTAssertEqual(wfB.rows.first(where: { $0.field == .speed })?.activeDomain, .controller)
    }

    // MARK: - E2E_T3_11 (F25, F27, F28, F30)

    func test_E2E_T3_11_DemoModePlusHTTPPreviewPlus120FPSFrameGate() async throws {
        let sim = DemoRideSimulator(startUptime: 100.0)
        let renderer = DashboardRenderer()
        var gate = DashboardFrameGate()

        // 120 FPS active vs 3 FPS static / 6 FPS ambient idle gate
        XCTAssertTrue(gate.shouldRenderFrame(at: 10.0, targetFPS: 120, idleGateEnabled: true, speedKmh: 0.1, powerWatts: 0.0, themeHasAmbientAnimation: false))
        // 0.1s later (< 0.333s * 0.92 for 3 FPS static) -> throttled
        XCTAssertFalse(gate.shouldRenderFrame(at: 10.1, targetFPS: 120, idleGateEnabled: true, speedKmh: 0.1, powerWatts: 0.0, themeHasAmbientAnimation: false))
        // Wake immediately -> 120 FPS (8.33ms interval)
        gate.wakeImmediately(at: 10.11)
        XCTAssertTrue(gate.shouldRenderFrame(at: 10.11, targetFPS: 120, idleGateEnabled: true, speedKmh: 0.1, powerWatts: 0.0, themeHasAmbientAnimation: false))
        XCTAssertTrue(gate.shouldRenderFrame(at: 10.12, targetFPS: 120, idleGateEnabled: true, speedKmh: 0.1, powerWatts: 0.0, themeHasAmbientAnimation: false))

        let demoSnap = sim.nextSnapshot(
            nowUptime: 108.0,
            profile: nil,
            dashboardConnected: false,
            dashboardStatusText: "Demo预览",
            navSimpleMode: false,
            activeNavigation: nil
        )
        XCTAssertTrue(demoSnap.isSimulated)

        let cgImg = try XCTUnwrap(renderer.renderCGImage(
            themeID: "hyper",
            signals: RenderSignals(snapshot: demoSnap, maxSpeedScale: 80, maxPowerWatts: 3000, nowUptime: 108.0),
            screenProfile: DashScreenProfiles.standard848x480
        ))
        let jpeg = try XCTUnwrap(DashboardRenderer.encodeJPEG(cgImg, quality: 0.8))

        let server = HTTPPreviewServer()
        let readyPort = LockedBox<UInt16>(0)
        server.onReadyPort = { readyPort.set($0) }
        server.statusProvider = {
            HTTPPreviewServer.StatusPayload(
                theme: "hyper",
                themeName: "WARP",
                demoMode: true,
                speedKmh: demoSnap.speedKmh ?? 0,
                rpm: demoSnap.motorRPM ?? 0,
                powerWatts: demoSnap.powerWatts ?? 0,
                voltage: demoSnap.batteryVoltageVolts ?? 0,
                current: demoSnap.lineCurrentAmps ?? 0,
                batteryPercent: demoSnap.batteryPercent ?? 0,
                ecuTempC: Int((demoSnap.controllerTempC ?? 0).rounded()),
                motorTempC: Int((demoSnap.motorTempC ?? 0).rounded()),
                source: "Demo",
                bleStatus: "demo",
                streamStatus: "preview",
                dashboardConnected: false,
                rttMs: nil,
                streamFPS: 120,
                circumferenceMeters: demoSnap.circumferenceMeters
            )
        }
        server.start(port: 0)
        defer { server.stop() }

        let bound = await AsyncPoller.waitUntil(timeout: 3.0) { readyPort.get() > 0 }
        XCTAssertTrue(bound)
        let port = readyPort.get()

        server.updateFrameJPEG(jpeg)
        let frameResp = try await HTTPClientHelper.get(port: port, path: "/frame.jpg")
        XCTAssertEqual(frameResp.statusCode, 200)
        XCTAssertEqual(Array(frameResp.body.prefix(2)), [0xFF, 0xD8])

        let statusResp = try await HTTPClientHelper.get(port: port, path: "/api/status")
        XCTAssertEqual(statusResp.statusCode, 200)
        let decoded = try JSONDecoder().decode(HTTPPreviewServer.StatusPayload.self, from: statusResp.body)
        XCTAssertTrue(decoded.demoMode)
        XCTAssertEqual(decoded.theme, "hyper")
        XCTAssertEqual(decoded.streamFPS, 120)
    }

    // MARK: - E2E_T3_12 (F10, F32)

    func test_E2E_T3_12_NinebotPairing0x5CToTelemetrySessionHandoff() async throws {
        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger()

        let nbID = UUID()
        let btName = "Ninebot_Handoff"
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
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: nbID, name: btName, rssi: -45, advertisedServiceUUIDs: services, localName: btName))
        broker.setDiscoveredServices(services, for: nbID)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: nbID)

        let responder = SimulatedNinebotVehicleResponder(broker: broker, btName: btName)
        responder.pairingBehavior = .requirePButton
        responder.start(pollInterval: 0.005)
        defer { responder.stop() }

        let profile = VehicleProfile.template(
            name: "Pairing Handoff",
            vehiclePluginID: NinebotTelemetrySession.pluginID
        )

        // Step 1: Isolated NinebotPairingSession 0x5B -> 0x5C -> 0x5D
        let pairing = NinebotPairingSession(broker: broker, secretStore: secretStore, logger: logger)
        try await pairing.connect(deviceID: nbID, scanName: btName)
        let newPwd = Data((0x21..<0x31))
        let pButtonTriggered = LockedBox(false)
        let pairResult = try await pairing.pairNewPassword(
            profileID: profile.id,
            key1: btName,
            newPwd: newPwd,
            channel: .nordic,
            bleBoardAddr: 0x04,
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
        XCTAssertEqual(pairResult.idx, 1)
        pairing.release()

        let leaseReleased = await AsyncPoller.waitUntil(timeout: 2.0) {
            broker.leaseHolder(for: nbID) == nil
        }
        XCTAssertTrue(leaseReleased)

        // Step 2: Operational NinebotTelemetrySession connects with stored credential and NEVER emits 0x5C
        let beforeCmdCount = responder.receivedCommands.count
        var nbConfig = NinebotVehicleConfig.preset(.twoWheeler)
        nbConfig.boundPeripheralID = nbID
        let session = NinebotTelemetrySession(config: nbConfig)
        session.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        defer { session.stop() }

        let authed = await AsyncPoller.waitUntil(timeout: 6.0) {
            session.isAuthenticated && session.latestTelemetry.originalBatteryPercent != nil
        }
        XCTAssertTrue(authed)
        let postPairingCommands = Array(responder.receivedCommands.dropFirst(beforeCmdCount))
        XCTAssertTrue(postPairingCommands.contains(0x5B))
        XCTAssertTrue(postPairingCommands.contains(0x5D))
        XCTAssertFalse(postPairingCommands.contains(0x5C), "Operational telemetry session must NEVER emit 0x5C")
    }

    // MARK: - E2E_T3_13 (F28, F29, F32)

    func test_E2E_T3_13_WeatherRainAlertPlusTPMSAlertPlusNavHUDInRenderer() async throws {
        // 1. Weather rain alert from AmapWeatherService
        let weatherSvc = AmapWeatherService(
            fetch: { path, _ in
                if path.contains("regeo") {
                    return Data(#"{"status":"1","regeocode":{"addressComponent":{"adcode":"310115"}}}"#.utf8)
                }
                return Data(#"{"status":"1","lives":[{"weather":"中雨","temperature":"19"}],"forecasts":[{"casts":[{"date":"2026-12-05","dayweather":"大雨","nightweather":"小雨"}]}]}"#.utf8)
            },
            uptimeClock: { 200.0 },
            localHour: { 14 }
        )
        await weatherSvc.refresh(key: "AMAP_WEATHER_KEY_1", gcj02: NavigationGeoPoint(latitude: 31.23, longitude: 121.50))
        XCTAssertEqual(weatherSvc.current.alertLevel, .rainingNow)
        XCTAssertGreaterThan(weatherSvc.current.bannerAlpha(atUptime: 202.0), 0.5)

        // 2. Ninebot 0x04:0x8A TPMS low-pressure alert decode
        var tpmsBytes = [UInt8](repeating: 0, count: TirePressureReading.ninebotPayloadLength)
        tpmsBytes[2] = UInt8((2.5 * 50.0).rounded()) // rear 2.5 bar
        tpmsBytes[3] = UInt8((1.4 * 50.0).rounded()) // front 1.4 bar -> alert!
        tpmsBytes[4] = UInt8(28 + 40)
        tpmsBytes[5] = UInt8(62 + 40) // front temp 62°C -> alert!
        let tpms = try XCTUnwrap(TirePressureReading.decodeNinebot0x8A(Data(tpmsBytes)))
        XCTAssertTrue(tpms.isFrontPressureAlert)
        XCTAssertTrue(tpms.isFrontTempAlert)
        XCTAssertTrue(tpms.hasAnyAlert)

        // 3. NavigationHUDState + TelemetryHub -> Renderer across embedded/belowKeepout/adaptiveLeft placements
        let nav = NavigationHUDState(
            status: .navigating,
            simpleMode: false,
            destinationName: "陆家嘴",
            maneuver: .turnRight,
            nextRoadName: "世纪大道",
            instruction: "前方120米右转",
            distanceToManeuverMeters: 120,
            remainingDistanceMeters: 2400,
            remainingDurationSeconds: 420,
            headingDegrees: 90,
            projectedRoutePoints: [ProjectedRoutePoint(x: 0.0, y: 0.3), ProjectedRoutePoint(x: 0.4, y: 0.7)],
            darkMapImageData: makeTestImageData()
        )
        let hub = TelemetryHub()
        let now = 202.0
        hub.publish(TelemetryObservation(
            origin: TelemetryOrigin(domain: .vehicleHead, pluginID: NinebotTelemetrySession.pluginID, displayLabel: "九号车机"),
            observedUptime: now,
            speedKmh: 31.0,
            batteryPercent: 72.0,
            tirePressure: tpms
        ))
        let produced = hub.produceSnapshot(
            profile: VehicleProfile.template(name: "Weather+TPMS+Nav"),
            navigation: nav,
            weather: weatherSvc.current,
            nowUptime: now
        )
        XCTAssertEqual(produced.snapshot.weather?.alertLevel, .rainingNow)
        XCTAssertEqual(produced.snapshot.tirePressure?.hasAnyAlert, true)

        let renderer = DashboardRenderer()
        let signals = RenderSignals(snapshot: produced.snapshot, nowUptime: now)
        for themeID in ["cockpit", "navhud", "purespeed"] {
            let img = renderer.renderCGImage(themeID: themeID, signals: signals, screenProfile: DashScreenProfiles.standard848x480)
            XCTAssertNotNil(img, "Theme \(themeID) should render Weather + TPMS + Nav HUD")
        }
        XCTAssertEqual(ThemeRegistry.overlayPlacement(forID: "cockpit").tpms, .embedded)
        XCTAssertEqual(ThemeRegistry.overlayPlacement(forID: "navhud").tpms, .belowKeepout)
        XCTAssertEqual(ThemeRegistry.overlayPlacement(forID: "purespeed").tpms, .adaptiveLeft)
    }

    // MARK: - E2E_T3_14 (F18, F24, F31)

    func test_E2E_T3_14_CalibratorCircumferenceUpdatePropagatesToLingboAndSnapshot() throws {
        let cal = CircumferenceCalibrator()
        cal.startRecording()
        // 100 revolutions in 10 seconds at 600 RPM (10 rev/sec)
        for sec in 0...10 {
            cal.recordControllerSample(rpm: 600, uptime: 100.0 + Double(sec))
        }
        let result = try XCTUnwrap(cal.stopRecording(knownDistanceMeters: 100.0))
        XCTAssertEqual(result.computedCircumferenceMeters, 1.0, accuracy: 0.02)

        var profile = VehicleProfile.template(
            name: "Calibrated Lingbo",
            controllerPluginID: LingboControllerDriver.pluginID,
            calibration: CalibrationSpec(
                circumferenceMeters: CalibrationSpec.defaultCircumferenceMeters,
                previousCircumferenceMeters: CalibrationSpec.defaultCircumferenceMeters
            )
        )
        let fixture = try FixtureLoader.loadLingboRealFrames()
        let f1 = try fixture.realFrame1Data()

        let driver = LingboControllerDriver(circumferenceMeters: profile.calibration.circumferenceMeters)
        let beforeObs = driver.ingestNotification(data: f1, characteristicUUID: LingboProtocol.notifyUUIDString, timestamp: Date(), uptime: 200.0)
        let speedBefore = try XCTUnwrap(beforeObs.first?.speedKmh)

        // Apply calibrated circumference and propagate to driver & TelemetryHub snapshot
        profile.calibration.previousCircumferenceMeters = profile.calibration.circumferenceMeters
        profile.calibration.circumferenceMeters = result.computedCircumferenceMeters
        driver.configure(profile: profile)

        let afterObs = driver.ingestNotification(data: f1, characteristicUUID: LingboProtocol.notifyUUIDString, timestamp: Date(), uptime: 201.0)
        let speedAfter = try XCTUnwrap(afterObs.first?.speedKmh)
        let expectedRatio = result.computedCircumferenceMeters / CalibrationSpec.defaultCircumferenceMeters
        XCTAssertEqual(speedAfter / speedBefore, expectedRatio, accuracy: 0.02)

        let hub = TelemetryHub()
        hub.publish(try XCTUnwrap(afterObs.first))
        let snap = hub.produceSnapshot(
            profile: profile,
            tripMetrics: TripMetricsInput(circumferenceMeters: profile.calibration.circumferenceMeters),
            nowUptime: 201.0
        ).snapshot
        XCTAssertEqual(snap.circumferenceMeters, result.computedCircumferenceMeters, accuracy: 0.001)
        XCTAssertEqual(snap.speedKmh ?? 0, speedAfter, accuracy: 0.001)
    }

    // MARK: - E2E_T3_15 (F13, F29, F30, F31, F32)

    @MainActor
    func test_E2E_T3_15_LoggerRedactionAcrossNinebotPairingLingboAndAmapNav() async throws {
        let logger = AppLogger(maxCount: 200)
        let secretStore = E2EFaultSecretStore()
        let broker = MockBLERadioBroker()

        let nbSecretPwd = "DEADBEEFCAFEBABE1122334455667788"
        let nbSecretSN = "N2GTC2401SECRET"
        let lbBondPwd = "LINGBO_SECRET_99"
        let amapKey = "AMAP_SECRET_KEY_XYZ987"

        // Register secrets across Ninebot pairing, Lingbo config, and Amap Nav
        let cred = NinebotCredential(
            snHex: NinebotHex.encode(Data(nbSecretSN.utf8)),
            pwdHex: nbSecretPwd,
            btName: "Ninebot_Redaction",
            authParamHex: "00112233445566778899AABBCCDDEEFF"
        )
        let profileID = UUID()
        try NinebotCredentialStorage.save(cred, profileID: profileID, secretStore: secretStore)
        let nbSession = NinebotTelemetrySession()
        nbSession.start(profile: VehicleProfile.template(id: profileID, name: "RedactTest"), broker: broker, secretStore: secretStore, logger: logger)
        defer { nbSession.stop() }

        let lbConfig = LingboVehicleConfig(ffc0Password: lbBondPwd)
        let lbDriver = LingboControllerDriver(config: lbConfig)
        _ = lbDriver.linkProfile
        logger.registerSecret(lbBondPwd)
        logger.log("Lingbo auth AT+BOND=\(lbBondPwd)", category: "LINGBO")

        let client = AmapWebServiceClient(
            transport: { url in
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (Data(#"{"status":"1","tips":[]}"#.utf8), resp)
            },
            logger: logger,
            secretStore: secretStore
        )
        try client.saveAPIKey(amapKey)
        _ = try await client.searchPOI(query: "外滩", around: nil)
        logger.log("GET https://restapi.amap.com/v3/assistant/inputtips?key=\(amapKey)&pwd=\(nbSecretPwd)", category: "NAV")

        // Wait briefly for NinebotTelemetrySession async start to register Ninebot secrets
        let nbRegistered = await AsyncPoller.waitUntil(timeout: 2.0) {
            logger.redact(nbSecretPwd) == "[REDACTED_KEY]"
        }
        XCTAssertTrue(nbRegistered)

        logger.log("Ninebot pairing SN=\(cred.snHex) authParam=\(cred.authParamHex) token=previewTokenSecret999", category: "NB-BLE")

        let server = HTTPPreviewServer()
        let readyPort = LockedBox<UInt16>(0)
        server.onReadyPort = { readyPort.set($0) }
        server.logsProvider = { logger.exportText() }
        server.start(port: 0)
        defer { server.stop() }

        let bound = await AsyncPoller.waitUntil(timeout: 3.0) { readyPort.get() > 0 }
        XCTAssertTrue(bound)
        let logsResp = try await HTTPClientHelper.get(port: readyPort.get(), path: "/api/logs")
        XCTAssertEqual(logsResp.statusCode, 200)
        let body = logsResp.bodyString ?? ""

        XCTAssertFalse(body.contains(nbSecretPwd))
        XCTAssertFalse(body.contains(cred.snHex))
        XCTAssertFalse(body.contains(cred.authParamHex))
        XCTAssertFalse(body.contains(lbBondPwd))
        XCTAssertFalse(body.contains(amapKey))
        XCTAssertFalse(body.contains("previewTokenSecret999"))
        XCTAssertTrue(body.contains("[REDACTED_KEY]") || body.contains("[REDACTED]"))
    }

    // MARK: - E2E_T3_16 (F8, F9, F11)

    func test_E2E_T3_16_CorruptHistoryRecoveryPlusProfileDeletePlusLegacyImport() throws {
        let tempDir = try makeTempDir(prefix: "e2e-t3-16")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let historyURL = tempDir.appendingPathComponent("eridekit_ride_history.json")
        try Data("{corrupt json".utf8).write(to: historyURL)

        let historyStore = RideHistoryStore(baseDirectory: tempDir)
        XCTAssertTrue(historyStore.records.isEmpty)
        XCTAssertNotNil(historyStore.lastLoadWarning)

        let files = try FileManager.default.contentsOfDirectory(atPath: tempDir.path)
        XCTAssertTrue(files.contains(where: { $0.hasPrefix("eridekit_ride_history.json.corrupt.") }))

        let profileStore = ProfileStore(baseDirectory: tempDir)
        let legacyProfile = VehicleProfile.template(name: "Legacy Bike")
        profileStore.add(legacyProfile, activate: true)

        let legacyData = try FixtureLoader.legacyLingboRideHistoryData()
        let importedCount = try historyStore.importLegacyJSON(
            data: legacyData,
            fallbackVehicleName: legacyProfile.name,
            assignProfileID: legacyProfile.id
        )
        XCTAssertGreaterThanOrEqual(importedCount, 2)

        profileStore.delete(id: legacyProfile.id)
        XCTAssertNil(profileStore.profile(for: legacyProfile.id))
        XCTAssertEqual(historyStore.records.count, importedCount, "Deleting a profile must preserve historical rides")
        XCTAssertTrue(historyStore.records.allSatisfy { $0.vehicleNameSnapshot == legacyProfile.name })
    }

    // MARK: - E2E_T3_17 (F15, F32)

    func test_E2E_T3_17_BLELinkSessionMTUChunkingPlusNinebotEnc2SerialSync() async throws {
        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger()
        let nbID = UUID()
        let btName = "Ninebot_MTU20"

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
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: nbID, name: btName, rssi: -50, advertisedServiceUUIDs: services, localName: btName))
        broker.setDiscoveredServices(services, for: nbID)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: nbID)

        // Force 20-byte MTU chunking on both inbound notifications & outbound writes
        let responder = SimulatedNinebotVehicleResponder(broker: broker, btName: btName, mtuChunkSize: 20)
        responder.batteryPercent = 68
        responder.voltageVolts = 51.9
        responder.start(pollInterval: 0.005)
        defer { responder.stop() }

        var nbConfig = NinebotVehicleConfig.preset(.twoWheeler)
        nbConfig.boundPeripheralID = nbID
        nbConfig.registerTable.estimatedRangeReg.enabled = false
        nbConfig.registerTable.remainingRangeReg.enabled = false
        nbConfig.registerTable.disStatusReg.enabled = false
        nbConfig.registerTable.mainPowerReg.enabled = false
        nbConfig.registerTable.tirePressureReg.enabled = false
        nbConfig.registerTable.referenceSpeedReg.enabled = false
        nbConfig.registerTable.powerReg.enabled = false
        var configs: [String: Data] = [:]
        if let d = nbConfig.encodedData() { configs[NinebotTelemetrySession.pluginID] = d }

        let profile = VehicleProfile.template(
            name: "MTU20 Ninebot",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            pluginConfigs: configs
        )
        let cred = NinebotCredential(
            snHex: NinebotHex.encode(Data("N2GTC2401A0001".utf8)),
            pwdHex: NinebotHex.encode(Data((0xA0..<0xB0))),
            btName: btName,
            authParamHex: NinebotHex.encode(Data((0x10..<0x20))),
            peripheralUUID: nbID.uuidString,
            nusChannel: .nordic,
            bleBoardAddr: 0x04
        )
        try NinebotCredentialStorage.save(cred, profileID: profile.id, secretStore: secretStore)

        let session = NinebotTelemetrySession(config: nbConfig)
        session.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        defer { session.stop() }

        let gotTelemetry = await AsyncPoller.waitUntil(timeout: 7.0, pollInterval: 0.02) {
            session.isAuthenticated
                && session.latestTelemetry.originalBatteryPercent == 68.0
                && (session.latestTelemetry.vehicleVoltageV ?? 0) > 51.0
                && session.latestTelemetry.successfulReads >= 2
        }
        XCTAssertTrue(gotTelemetry, "Expected Enc2 assembler & cipher serial sync to succeed across 20-byte MTU chunks")

        // Also confirm MockBLELinkSession chunked outbound writes <= 20B
        let mockSession = try XCTUnwrap(broker.session(for: .vehicleHead))
        XCTAssertTrue(mockSession.transmittedChunks.allSatisfy { $0.chunk.count <= 20 })
        XCTAssertGreaterThan(mockSession.transmittedChunks.count, 3)
    }

    // MARK: - E2E_T3_18 (F26, F27, F33)

    func test_E2E_T3_18_ScreenProfileSwitch5inTo7inRebuildsPixelBufferPool() throws {
        let renderer = DashboardRenderer()
        let snap = UnifiedRideSnapshot(
            speedKmh: 45.0,
            powerWatts: 1500.0,
            batteryPercent: 78.0,
            batteryVoltageVolts: 74.2
        )
        let signals = RenderSignals(snapshot: snap, maxSpeedScale: 80, maxPowerWatts: 3000, nowUptime: 10.0)

        let fiveIn = NinebotDashboardModel.fiveInch.screenProfile
        let sevenIn = NinebotDashboardModel.sevenInch.screenProfile
        let fourThree = NinebotDashboardModel.fourThreeInch.screenProfile

        let buf5 = try XCTUnwrap(renderer.renderPixelBuffer(themeID: "cockpit", signals: signals, screenProfile: fiveIn))
        XCTAssertEqual(CVPixelBufferGetWidth(buf5), 848)
        XCTAssertEqual(CVPixelBufferGetHeight(buf5), 480)

        let buf7 = try XCTUnwrap(renderer.renderPixelBuffer(themeID: "cockpit", signals: signals, screenProfile: sevenIn))
        XCTAssertEqual(CVPixelBufferGetWidth(buf7), 1024)
        XCTAssertEqual(CVPixelBufferGetHeight(buf7), 600)

        let buf43 = try XCTUnwrap(renderer.renderPixelBuffer(themeID: "cockpit", signals: signals, screenProfile: fourThree))
        XCTAssertEqual(CVPixelBufferGetWidth(buf43), 480)
        XCTAssertEqual(CVPixelBufferGetHeight(buf43), 272)

        // Verify DashScaleMetrics scales reference 848x480 geometry proportionally to 1024x600
        let metrics7 = DashScaleMetrics(screenProfile: sevenIn)
        let mapped = metrics7.mapRect(CGRect(x: 0, y: 0, width: 848, height: 480))
        XCTAssertGreaterThan(mapped.width, 848)
        XCTAssertGreaterThan(mapped.height, 480)
        XCTAssertEqual(NinebotDashboardModel.matching(screenProfile: sevenIn), .sevenInch)
    }
}
