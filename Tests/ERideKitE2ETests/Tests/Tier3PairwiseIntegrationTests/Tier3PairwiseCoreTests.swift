import CoreVideo
import Darwin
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

final class Tier3PairwiseCoreTests: XCTestCase {

    // MARK: - Helpers

    private func makeCredential(
        sn: Data = Data("N2GTC2401A0001".utf8),
        pwd: Data = Data((0xA0..<0xB0)),
        authParam: Data = Data((0x10..<0x20)),
        btName: String = "Ninebot_E2E",
        peripheralID: UUID,
        nusChannel: NinebotNUSChannel? = .nordic,
        bleBoardAddr: UInt8? = 0x04
    ) -> NinebotCredential {
        NinebotCredential(
            snHex: NinebotHex.encode(sn),
            pwdHex: NinebotHex.encode(pwd),
            btName: btName,
            authParamHex: NinebotHex.encode(authParam),
            ident: "nb_e2e",
            advVersion: 3,
            model: 2,
            peripheralUUID: peripheralID.uuidString,
            nusChannel: nusChannel,
            bleBoardAddr: bleBoardAddr,
            createdAt: Date()
        )
    }

    private func configureNinebotMockPeripheral(
        on broker: MockBLERadioBroker,
        peripheralID: UUID,
        btName: String = "Ninebot_E2E",
        includeNinebotChannel: Bool = false
    ) {
        var services = [NinebotTelemetrySession.nordicServiceUUID]
        var chars: [String: [String]] = [
            NinebotTelemetrySession.nordicServiceUUID: [
                NinebotTelemetrySession.nordicWriteUUID,
                NinebotTelemetrySession.nordicNotifyUUID,
            ],
            "00001800-0000-1000-8000-00805F9B34FB": [
                NinebotTelemetrySession.deviceNameUUID,
            ],
        ]
        if includeNinebotChannel {
            services.append(NinebotTelemetrySession.ninebotServiceUUID)
            chars[NinebotTelemetrySession.ninebotServiceUUID] = [
                NinebotTelemetrySession.ninebotWriteUUID,
                NinebotTelemetrySession.ninebotNotifyUUID,
            ]
        }
        broker.simulateDiscover(
            BLEDiscoveredPeripheral(
                id: peripheralID,
                name: btName,
                rssi: -52,
                advertisedServiceUUIDs: services,
                localName: btName
            )
        )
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
        broker.simulateDiscover(
            BLEDiscoveredPeripheral(
                id: peripheralID,
                name: name,
                rssi: -48,
                advertisedServiceUUIDs: services,
                localName: name
            )
        )
        broker.setDiscoveredServices(services, for: peripheralID)
        broker.setSimulatedCharacteristics(chars, supportsBothWriteModes: true, for: peripheralID)
    }

    private func makeRouteJSON(roadName: String = "世纪大道", maneuverInstruction: String = "向右转进入世纪大道") throws -> Data {
        let obj: [String: Any] = [
            "status": "1",
            "info": "OK",
            "route": [
                "paths": [
                    [
                        "distance": "1200",
                        "duration": "240",
                        "steps": [
                            [
                                "instruction": "沿当前道路直行300米",
                                "road_name": "张杨路",
                                "action": "直行",
                                "step_distance": "300",
                                "cost": ["duration": "60"],
                                "polyline": "121.520000,31.230000;121.522000,31.230000"
                            ],
                            [
                                "instruction": maneuverInstruction,
                                "road_name": roadName,
                                "action": "右转",
                                "step_distance": "900",
                                "cost": ["duration": "180"],
                                "polyline": "121.522000,31.230000;121.530000,31.230000"
                            ]
                        ]
                    ]
                ]
            ]
        ]
        return try JSONSerialization.data(withJSONObject: obj)
    }

    // MARK: - E2E_T3_01 (F1, F6, F7, F18, F22, F27)

    func test_E2E_T3_01_NinebotHead_LingboCtrl_5inDisplay_MixedPercentAndVoltage_AutoRide() async throws {
        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger(maxCount: 200)

        let nbID = UUID()
        let lbID = UUID()
        configureNinebotMockPeripheral(on: broker, peripheralID: nbID)
        configureLingboMockPeripheral(on: broker, peripheralID: lbID)

        var nbConfig = NinebotVehicleConfig.preset(.twoWheeler)
        nbConfig.boundPeripheralID = nbID
        nbConfig.tftWakeEnabled = false

        let lbConfig = LingboVehicleConfig(adaptivePollingEnabled: true, manualPollIntervalMs: 100, isAlwaysPowered: false)
        var configs: [String: Data] = [:]
        if let nbData = nbConfig.encodedData() { configs[NinebotTelemetrySession.pluginID] = nbData }
        if let lbData = lbConfig.encodedData() { configs[LingboControllerDriver.pluginID] = lbData }

        let profile = VehicleProfile.template(
            name: "Mixed 72V Ride",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            displayPluginID: NinebotDisplayPlugin.pluginID,
            controllerPluginID: LingboControllerDriver.pluginID,
            batteryPack: BatteryPackSpec(
                platform: .v72,
                chemistry: .ncm,
                capacityAh: 35.0,
                baseWhPerKm: 28.0,
                batteryPercentSourcePreference: .automatic
            ),
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.controller, .vehicleHead, .phoneSensor],
                powerPriority: [.controller, .vehicleHead, .batteryBMS],
                batteryPercentPriority: [.vehicleHead, .batteryBMS, .controller],
                batteryVoltagePriority: [.controller, .batteryBMS, .vehicleHead]
            ),
            autoRide: AutoRidePolicy(
                enabled: true,
                promotionMinSpeedKmh: 5.0,
                promotionSpeedDurationSec: 2.0,
                promotionMinDistanceMeters: 10.0,
                promotionMinPowerWatts: 150.0,
                promotionPowerDurationSec: 2.0,
                powerOffDebounceSeconds: 1.0,
                archiveMinDistanceKm: 0.01,
                archiveMinActiveSeconds: 2.0
            ),
            pluginConfigs: configs
        )

        let cred = makeCredential(peripheralID: nbID)
        try NinebotCredentialStorage.save(cred, profileID: profile.id, secretStore: secretStore)

        let nbResponder = SimulatedNinebotVehicleResponder(broker: broker)
        nbResponder.batteryPercent = 79
        nbResponder.voltageVolts = 54.0 // Decoupled voltage prefers controller
        nbResponder.setVehicleUnlockedReady(true)
        nbResponder.start(pollInterval: 0.005)
        defer { nbResponder.stop() }

        let lbFrame = SimulatedLingboPeripheralResponder.makeFOCMonitorFrame(
            rpm: 650,
            vdc: 76.4,
            idc: 20.0,
            gear: 3
        )
        let lbResponder = SimulatedLingboPeripheralResponder(broker: broker, focFrames: [lbFrame])
        lbResponder.start(pollInterval: 0.005)
        defer { lbResponder.stop() }

        let hub = TelemetryHub()
        let hubBox = LockedBox(hub)

        let nbSession = NinebotTelemetrySession(config: nbConfig)
        nbSession.onObservation = { obs in
            hubBox.value.publish(obs)
        }
        nbSession.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        defer { nbSession.stop() }

        let lbDriver = LingboControllerDriver(config: lbConfig, circumferenceMeters: profile.calibration.circumferenceMeters)
        let lbClient = GenericControllerClient(driver: lbDriver, broker: broker, logger: logger, bindBrokerDiscovery: false)
        lbClient.boundPeripheralID = lbID
        lbClient.configure(profile: profile)
        lbClient.onObservation = { obs in
            hubBox.value.publish(obs)
        }
        lbClient.start()
        defer { lbClient.stop() }

        let gotBoth = await AsyncPoller.waitUntil(timeout: 8.0, pollInterval: 0.02) {
            let now = ProcessInfo.processInfo.systemUptime
            let out = hub.produceSnapshot(profile: profile, nowUptime: now)
            return out.snapshot.batteryPercent == 79.0
                && (out.snapshot.batteryVoltageVolts ?? 0) > 76.0
                && (out.snapshot.speedKmh ?? 0) > 10.0
                && out.ownership[.batteryPercent]?.domain == .vehicleHead
                && out.ownership[.batteryVoltage]?.domain == .controller
                && out.ownership[.speed]?.domain == .controller
        }
        XCTAssertTrue(gotBoth, "Expected mixed Ninebot % + Lingbo V/speed snapshot")

        // Drive 5-state AutoRide + TripRecorder + 5-inch Renderer
        var autoRide = AutoRideSessionController()
        let recorder = TripRecorder()
        let renderer = DashboardRenderer()
        let baseUptime = ProcessInfo.processInfo.systemUptime

        let first = hub.produceSnapshot(profile: profile, nowUptime: baseUptime)
        let a1 = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: baseUptime,
            policy: profile.autoRide,
            hasEligibleHardwarePowerSource: true,
            powerEvidences: first.powerEvidences,
            currentSpeedKmh: first.snapshot.speedKmh,
            currentPowerWatts: first.snapshot.powerWatts
        ))
        XCTAssertEqual(autoRide.phase, .armed)
        XCTAssertTrue(a1.contains(.beginArmedPreBuffer))
        recorder.beginArmedPreBuffer(profile: profile)
        recorder.recordStep(
            snapshot: first.snapshot,
            profile: profile,
            phase: autoRide.phase,
            allowTripIntegration: true,
            allowGPSRecording: true,
            nowUptime: baseUptime
        )

        // Advance >= 2.1s with active speed/power -> promotes .armed -> .riding
        let rideUptime = baseUptime + 2.5
        let second = hub.produceSnapshot(
            profile: profile,
            tripMetrics: recorder.recordStep(
                snapshot: first.snapshot,
                profile: profile,
                phase: .armed,
                allowTripIntegration: true,
                allowGPSRecording: true,
                nowUptime: rideUptime
            ),
            nowUptime: rideUptime
        )
        let a2 = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: rideUptime,
            policy: profile.autoRide,
            hasEligibleHardwarePowerSource: true,
            powerEvidences: first.powerEvidences,
            currentSpeedKmh: second.snapshot.speedKmh,
            currentPowerWatts: second.snapshot.powerWatts,
            armedDistanceMeters: recorder.armedDistanceMeters
        ))
        XCTAssertEqual(autoRide.phase, .riding)
        XCTAssertTrue(a2.contains(.commitArmedPreBufferToRide))
        recorder.commitArmedPreBuffer(profile: profile)

        let signals = RenderSignals(snapshot: second.snapshot, maxSpeedScale: 80, maxPowerWatts: 3000, nowUptime: rideUptime)
        let frame = renderer.renderFrame(
            themeID: "cockpit",
            signals: signals,
            screenProfile: NinebotDashboardModel.fiveInch.screenProfile
        )
        XCTAssertNotNil(frame)
        XCTAssertEqual(frame?.width, 848)
        XCTAssertEqual(frame?.height, 480)
        XCTAssertNotNil(frame.flatMap { DashboardRenderer.pixelBuffer(from: $0) })
    }

    // MARK: - E2E_T3_02 (F19, F21, F28, F33)

    func test_E2E_T3_02_NinebotHead_LingboCtrl_7inDisplay_VoltageEstFallback_DaylightLightSync() async throws {
        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger()
        let nbID = UUID()
        configureNinebotMockPeripheral(on: broker, peripheralID: nbID)

        var nbConfig = NinebotVehicleConfig.preset(.twoWheeler)
        nbConfig.boundPeripheralID = nbID
        nbConfig.nativeOverlaySyncEnabled = true
        nbConfig.tftWakeEnabled = true

        var configs: [String: Data] = [:]
        if let d = nbConfig.encodedData() { configs[NinebotTelemetrySession.pluginID] = d }

        let profile = VehicleProfile.template(
            name: "7in Daylight Fallback",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            displayPluginID: NinebotDisplayPlugin.pluginID,
            controllerPluginID: LingboControllerDriver.pluginID,
            batteryPack: BatteryPackSpec(
                platform: .v72,
                chemistry: .ncm,
                capacityAh: 40.0,
                baseWhPerKm: 30.0,
                batteryPercentSourcePreference: .automatic
            ),
            fieldAuthority: FieldAuthorityPolicy(
                batteryPercentPriority: [.vehicleHead, .batteryBMS],
                batteryVoltagePriority: [.controller, .vehicleHead],
                allowVoltageEstimatedSOCFallback: true
            ),
            pluginConfigs: configs
        )

        try NinebotCredentialStorage.save(makeCredential(peripheralID: nbID), profileID: profile.id, secretStore: secretStore)

        // Suppress Ninebot battery% so BatteryResolver falls back to Lingbo voltage estimation
        let nbResponder = SimulatedNinebotVehicleResponder(broker: broker)
        nbResponder.suppressedFields = [.battery]
        nbResponder.setVehicleUnlockedReady(true)
        nbResponder.start(pollInterval: 0.005)
        defer { nbResponder.stop() }

        let nbSession = NinebotTelemetrySession(config: nbConfig)
        let router = CapabilityRouter()
        router.register(plugins: [nbSession])

        nbSession.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        defer { nbSession.stop() }

        let authed = await AsyncPoller.waitUntil(timeout: 5.0) { nbSession.isAuthenticated }
        XCTAssertTrue(authed)

        // Publish Lingbo voltage without any batteryPercent -> VoltageBatteryEstimator fallback
        let hub = TelemetryHub()
        let now = ProcessInfo.processInfo.systemUptime
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: LingboControllerDriver.pluginID, displayLabel: "凌博 FOC")
        hub.publish(TelemetryObservation(
            origin: ctrlOrigin,
            observedUptime: now,
            speedKmh: 41.0,
            motorRPM: 700,
            busVoltageVolts: 76.8,
            lineCurrentAmps: 12.0,
            powerWatts: 921.6,
            batteryVoltageVolts: 76.8
        ))

        let produced = hub.produceSnapshot(profile: profile, nowUptime: now)
        XCTAssertTrue(produced.snapshot.batteryIsEstimated)
        XCTAssertNotNil(produced.snapshot.batteryPercent)
        XCTAssertGreaterThan(produced.snapshot.batteryPercent ?? 0, 50.0)
        XCTAssertEqual(produced.snapshot.batteryNominalVoltage, 72.0)

        // Daylight theme is light appearance -> CapabilityRouter triggers Ninebot 0x23:0x06 idx=0xF7
        let daylight = ThemeRegistry.descriptor(forID: "daylight")
        XCTAssertEqual(daylight?.isLightAppearance, true)
        router.syncOverlayAppearance(isLight: daylight?.isLightAppearance ?? false)

        let synced = await AsyncPoller.waitUntil(timeout: 2.0) {
            nbResponder.overlayLightHistory == [true]
        }
        XCTAssertTrue(synced, "Expected Ninebot native overlay sync [true] for daylight theme")

        // Render on 7-inch profile (1024x600)
        let renderer = DashboardRenderer()
        let sevenIn = NinebotDashboardModel.sevenInch.screenProfile
        let buf = renderer.renderPixelBuffer(
            themeID: "daylight",
            signals: RenderSignals(snapshot: produced.snapshot, appearanceMode: .light, nowUptime: now),
            screenProfile: sevenIn
        )
        XCTAssertNotNil(buf)
        XCTAssertEqual(buf.map { CVPixelBufferGetWidth($0) }, 1024)
        XCTAssertEqual(buf.map { CVPixelBufferGetHeight($0) }, 600)
    }

    // MARK: - E2E_T3_03 (F19, F26, F29, F33)

    @MainActor
    func test_E2E_T3_03_NinebotHead_NoCtrl_4in3Display_PreferVehicle_NavHud() async throws {
        let profile = VehicleProfile.template(
            name: "Stock Ninebot 4.3in Nav",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            displayPluginID: NinebotDisplayPlugin.pluginID,
            controllerPluginID: nil,
            batteryPack: BatteryPackSpec(
                platform: .v48,
                chemistry: .ncm,
                batteryPercentSourcePreference: .preferVehicleOrBMS
            ),
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.vehicleHead, .phoneSensor],
                powerPriority: [.vehicleHead],
                batteryPercentPriority: [.vehicleHead, .batteryBMS],
                batteryVoltagePriority: [.vehicleHead],
                rangePriority: [.vehicleHead],
                allowVoltageEstimatedSOCFallback: false
            ),
            rangePolicy: RangePolicy(mode: .vehicleReported, fallbackToCalculatedWhenVehicleUnavailable: false)
        )

        let hub = TelemetryHub()
        let now = ProcessInfo.processInfo.systemUptime
        let nbOrigin = TelemetryOrigin(domain: .vehicleHead, pluginID: NinebotTelemetrySession.pluginID, displayLabel: "九号车机")
        hub.publish(TelemetryObservation(
            origin: nbOrigin,
            observedUptime: now,
            speedKmh: 27.5,
            powerWatts: 520.0,
            batteryPercent: 64.0,
            batteryVoltageVolts: 50.8,
            estimatedRangeKm: 33.4,
            vehicleMainPowerOn: true
        ))

        let routeData = try makeRouteJSON()
        let client = AmapWebServiceClient(transport: { url in
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (routeData, resp)
        })
        let navEngine = CyclingNavigationEngine(client: client, uptimeClock: { now })
        let dest = NavigationPOI(
            id: "poi_1",
            name: "世纪公园",
            address: "浦东新区",
            location: NavigationGeoPoint(latitude: 31.2200, longitude: 121.5500)
        )
        try await navEngine.startNavigation(
            originWGS84: NavigationGeoPoint(latitude: 31.2300, longitude: 121.5200),
            destination: dest,
            mode: .ebike,
            simpleMode: true,
            key: "TEST_AMAP_KEY_12345"
        )
        XCTAssertEqual(navEngine.hudState?.status, .navigating)

        let produced = hub.produceSnapshot(
            profile: profile,
            navigation: navEngine.hudState,
            nowUptime: now
        )
        XCTAssertEqual(produced.snapshot.batteryPercent, 64.0)
        XCTAssertFalse(produced.snapshot.batteryIsEstimated)
        XCTAssertEqual(produced.snapshot.estimatedRangeKm, 33.4)
        XCTAssertEqual(produced.snapshot.rangeMode, .vehicleReported)
        XCTAssertEqual(produced.snapshot.navigation?.destinationName, "世纪公园")

        let placement = ThemeRegistry.overlayPlacement(forID: "navhud")
        XCTAssertEqual(placement.nav, .embedded)

        let fourThree = NinebotDashboardModel.fourThreeInch
        XCTAssertEqual(fourThree.resolution.width, 480)
        XCTAssertEqual(fourThree.resolution.height, 272)
        let metrics = DashScaleMetrics(screenProfile: fourThree.screenProfile)
        XCTAssertGreaterThan(metrics.uniformScale, 0)

        let renderer = DashboardRenderer()
        let cgImg = renderer.renderCGImage(
            themeID: "navhud",
            signals: RenderSignals(snapshot: produced.snapshot, nowUptime: now),
            screenProfile: fourThree.screenProfile
        )
        XCTAssertNotNil(cgImg)
        XCTAssertEqual(cgImg?.width, 480)
        XCTAssertEqual(cgImg?.height, 272)
    }

    // MARK: - E2E_T3_04 (F20, F22, F31)

    func test_E2E_T3_04_NoHead_LingboCtrlAlwaysPowered_NoDisplay_MotionDerived() async throws {
        let broker = MockBLERadioBroker()
        let ctrlID = UUID()
        configureLingboMockPeripheral(on: broker, peripheralID: ctrlID)

        let lbConfig = LingboVehicleConfig(adaptivePollingEnabled: true, manualPollIntervalMs: 100, isAlwaysPowered: true)
        var configs: [String: Data] = [:]
        if let d = lbConfig.encodedData() { configs[LingboControllerDriver.pluginID] = d }

        let profile = VehicleProfile.template(
            name: "AlwaysPowered Lingbo",
            vehiclePluginID: nil,
            displayPluginID: nil,
            controllerPluginID: LingboControllerDriver.pluginID,
            autoRide: AutoRidePolicy(
                enabled: true,
                promotionMinSpeedKmh: 5.0,
                promotionSpeedDurationSec: 1.5,
                promotionMinPowerWatts: 150.0,
                promotionPowerDurationSec: 1.5,
                allowMotionDerivedPowerEvidence: true
            ),
            pluginConfigs: configs
        )

        let stationaryFrame = SimulatedLingboPeripheralResponder.makeFOCMonitorFrame(rpm: 0, vdc: 72.0, idc: 0.0)
        let movingFrame = SimulatedLingboPeripheralResponder.makeFOCMonitorFrame(rpm: 680, vdc: 72.0, idc: 15.0)
        let responder = SimulatedLingboPeripheralResponder(broker: broker, focFrames: [stationaryFrame])
        responder.start(pollInterval: 0.005)
        defer { responder.stop() }

        let driver = LingboControllerDriver(config: lbConfig, circumferenceMeters: profile.calibration.circumferenceMeters)
        let client = GenericControllerClient(driver: driver, broker: broker, bindBrokerDiscovery: false)
        client.boundPeripheralID = ctrlID
        client.configure(profile: profile)

        let latestObs = LockedBox<TelemetryObservation?>(nil)
        client.onObservation = { obs in
            latestObs.set(obs)
        }
        client.start()
        defer { client.stop() }

        let gotStationary = await AsyncPoller.waitUntil(timeout: 4.0) {
            latestObs.get() != nil
        }
        XCTAssertTrue(gotStationary)
        XCTAssertEqual(latestObs.get()?.powerEvidence?.tier, .motionDerived)
        XCTAssertEqual(latestObs.get()?.powerEvidence?.state, .off)

        var autoRide = AutoRideSessionController()
        let t0 = ProcessInfo.processInfo.systemUptime
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t0,
            policy: profile.autoRide,
            hasEligibleHardwarePowerSource: true,
            powerEvidences: [latestObs.get()!.powerEvidence!],
            currentSpeedKmh: latestObs.get()?.speedKmh,
            currentPowerWatts: latestObs.get()?.powerWatts
        ))
        XCTAssertEqual(autoRide.phase, .idle)

        // Now vehicle moves -> motionDerived switches to .on -> .armed -> .riding
        responder.setFOCFrames([movingFrame])
        let gotMoving = await AsyncPoller.waitUntil(timeout: 4.0) {
            latestObs.get()?.powerEvidence?.state == .on && (latestObs.get()?.speedKmh ?? 0) > 10.0
        }
        XCTAssertTrue(gotMoving)

        // Tick 1 while in .armed starts the promotion speed/power timer
        let t1 = t0 + 0.5
        let obsMove = latestObs.get()!
        XCTAssertEqual(obsMove.powerEvidence?.tier, .motionDerived)
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t1,
            policy: profile.autoRide,
            hasEligibleHardwarePowerSource: true,
            powerEvidences: [obsMove.powerEvidence!],
            currentSpeedKmh: obsMove.speedKmh,
            currentPowerWatts: obsMove.powerWatts
        ))
        XCTAssertEqual(autoRide.phase, .armed)

        // Tick 2 while in .armed starts duration tracking; Tick 3 after >= promotionSpeedDurationSec promotes to .riding
        let t1b = t1 + 0.5
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t1b,
            policy: profile.autoRide,
            hasEligibleHardwarePowerSource: true,
            powerEvidences: [obsMove.powerEvidence!],
            currentSpeedKmh: obsMove.speedKmh,
            currentPowerWatts: obsMove.powerWatts
        ))
        XCTAssertEqual(autoRide.phase, .armed)

        let t2 = t1b + 2.0
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t2,
            policy: profile.autoRide,
            hasEligibleHardwarePowerSource: true,
            powerEvidences: [obsMove.powerEvidence!],
            currentSpeedKmh: obsMove.speedKmh,
            currentPowerWatts: obsMove.powerWatts
        ))
        XCTAssertEqual(autoRide.phase, .riding)
    }

    // MARK: - E2E_T3_05 (F6, F19, F22, F23)

    func test_E2E_T3_05_NoHead_NoCtrl_PhoneOnly_ManualRide_VoltageUnavailable() throws {
        let profile = VehicleProfile.phoneOnlyPreset(name: "Phone Only Commuter")
        let hub = TelemetryHub()
        let t0 = ProcessInfo.processInfo.systemUptime
        let phoneOrigin = TelemetryOrigin(domain: .phoneSensor, pluginID: "platform.location", displayLabel: "手机GPS")

        hub.publish(TelemetryObservation(
            origin: phoneOrigin,
            observedUptime: t0,
            speedKmh: 22.4,
            altitudeMeters: 12.0,
            headingDegrees: 90.0,
            gpsAccuracyMeters: 4.0,
            hasGPSFix: true,
            latitudeWGS84: 31.2304,
            longitudeWGS84: 121.4737,
            powerEvidence: PowerEvidence(origin: phoneOrigin, state: .on, tier: .ineligible, observedUptime: t0, reason: "GPS only")
        ))

        let produced = hub.produceSnapshot(profile: profile, nowUptime: t0)
        XCTAssertEqual(produced.snapshot.speedKmh, 22.4)
        XCTAssertNil(produced.snapshot.batteryPercent)
        XCTAssertNil(produced.snapshot.batteryVoltageVolts)
        XCTAssertNil(produced.snapshot.estimatedRangeKm)

        var autoRide = AutoRideSessionController()
        // Auto-ride stays idle in phone-only mode
        let evalActions = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t0,
            policy: profile.autoRide,
            hasEligibleHardwarePowerSource: false,
            powerEvidences: produced.powerEvidences,
            currentSpeedKmh: produced.snapshot.speedKmh
        ))
        XCTAssertTrue(evalActions.isEmpty)
        XCTAssertEqual(autoRide.phase, .idle)

        // Manual start + TripRecorder + manual stop
        let startActions = autoRide.triggerManualRideStart(nowUptime: t0)
        XCTAssertEqual(autoRide.phase, .riding)
        XCTAssertTrue(startActions.contains(.ensureRideKeepAlive))

        let recorder = TripRecorder()
        recorder.beginManualTrip(profile: profile, uptime: t0)
        for step in 1...20 {
            let u = t0 + Double(step) * 1.0
            hub.publish(TelemetryObservation(
                origin: phoneOrigin,
                observedUptime: u,
                speedKmh: 22.4,
                altitudeMeters: 12.0,
                headingDegrees: 90.0,
                gpsAccuracyMeters: 4.0,
                hasGPSFix: true,
                latitudeWGS84: 31.2304 + Double(step) * 0.00005,
                longitudeWGS84: 121.4737 + Double(step) * 0.00005
            ))
            let snap = hub.produceSnapshot(profile: profile, nowUptime: u).snapshot
            recorder.recordStep(
                snapshot: snap,
                profile: profile,
                phase: autoRide.phase,
                allowTripIntegration: true,
                allowGPSRecording: true,
                nowUptime: u
            )
        }
        XCTAssertGreaterThan(recorder.currentTripDistanceKm, 0.10)

        let stopActions = autoRide.triggerManualRideStop(
            distanceKm: recorder.currentTripDistanceKm,
            activeSeconds: recorder.currentTripActiveSeconds,
            policy: profile.autoRide,
            archiveNotificationEnabled: true
        )
        XCTAssertEqual(autoRide.phase, .idle)
        XCTAssertTrue(stopActions.contains(.archiveTrip(notifyUser: true)))

        let archived = recorder.makeArchiveRecord(circumferenceMeters: profile.calibration.circumferenceMeters, profile: profile)
        XCTAssertEqual(archived.record.primaryDomain, .phoneSensor)
        XCTAssertFalse(archived.record.hasAuthoritativePowerSource)
    }

    // MARK: - E2E_T3_06 (F14, F16, F31, F32)

    func test_E2E_T3_06_BrokerDualSlotContention_NinebotAndLingboSimultaneousPoll() async throws {
        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger()

        let nbID = UUID()
        let lbID = UUID()
        configureNinebotMockPeripheral(on: broker, peripheralID: nbID)
        configureLingboMockPeripheral(on: broker, peripheralID: lbID)

        // Contention rule 1: controller slot refuses peripherals advertising Nordic/Ninebot NUS
        let ctrlCheck = DeviceLeaseTable.validateDiscoveredServices(
            [NinebotTelemetrySession.nordicServiceUUID],
            for: .controller,
            profile: LingboControllerDriver().linkProfile
        )
        XCTAssertNotNil(ctrlCheck)

        // Contention rule 2: exclusive lease prevents vehicleHead from stealing controller peripheral
        XCTAssertTrue(broker.acquireLease(peripheralID: lbID, for: .controller))
        XCTAssertFalse(broker.acquireLease(peripheralID: lbID, for: .vehicleHead))
        broker.releaseLease(peripheralID: lbID, for: .controller)

        let nbConfig = NinebotVehicleConfig.preset(.twoWheeler)
        let lbConfig = LingboVehicleConfig(adaptivePollingEnabled: true, manualPollIntervalMs: 100)
        var configs: [String: Data] = [:]
        if let d = nbConfig.encodedData() { configs[NinebotTelemetrySession.pluginID] = d }
        if let d = lbConfig.encodedData() { configs[LingboControllerDriver.pluginID] = d }

        let profile = VehicleProfile.template(
            name: "Dual Slot Contention",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            controllerPluginID: LingboControllerDriver.pluginID,
            pluginConfigs: configs
        )
        try NinebotCredentialStorage.save(makeCredential(peripheralID: nbID), profileID: profile.id, secretStore: secretStore)

        let nbResponder = SimulatedNinebotVehicleResponder(broker: broker)
        nbResponder.batteryPercent = 91
        nbResponder.start(pollInterval: 0.005)
        defer { nbResponder.stop() }

        let lbResponder = SimulatedLingboPeripheralResponder(broker: broker)
        lbResponder.start(pollInterval: 0.005)
        defer { lbResponder.stop() }

        let nbSession = NinebotTelemetrySession(config: nbConfig)
        let nbObsCount = LockedBox(0)
        nbSession.onObservation = { obs in
            if obs.batteryPercent != nil { nbObsCount.withValue { $0 += 1 } }
        }

        let lbDriver = LingboControllerDriver(config: lbConfig)
        let lbClient = GenericControllerClient(driver: lbDriver, broker: broker, logger: logger, bindBrokerDiscovery: false)
        lbClient.boundPeripheralID = lbID
        lbClient.configure(profile: profile)
        let lbObsCount = LockedBox(0)
        lbClient.onObservation = { obs in
            if obs.motorRPM != nil { lbObsCount.withValue { $0 += 1 } }
        }

        // Start both simultaneously
        nbSession.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        lbClient.start()
        defer {
            nbSession.stop()
            lbClient.stop()
        }

        let bothPolled = await AsyncPoller.waitUntil(timeout: 6.0, pollInterval: 0.02) {
            nbSession.isAuthenticated && nbObsCount.get() >= 1 && lbObsCount.get() >= 2
        }
        XCTAssertTrue(bothPolled)
        XCTAssertEqual(broker.leaseHolder(for: nbID), .vehicleHead)
        XCTAssertEqual(broker.leaseHolder(for: lbID), .controller)
    }

    // MARK: - E2E_T3_07 (F18, F21, F32)

    func test_E2E_T3_07_FieldArbiterYieldNotifiesNinebotAutoSlowdownOnControllerTakeover() async throws {
        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger()
        let nbID = UUID()
        configureNinebotMockPeripheral(on: broker, peripheralID: nbID)

        var nbConfig = NinebotVehicleConfig.preset(.twoWheeler)
        nbConfig.boundPeripheralID = nbID
        // Disable unrelated registers so poll loop rapidly hits referenceSpeed/power before & after yield
        nbConfig.registerTable.voltageReg.enabled = false
        nbConfig.registerTable.estimatedRangeReg.enabled = false
        nbConfig.registerTable.remainingRangeReg.enabled = false
        nbConfig.registerTable.disStatusReg.enabled = false
        nbConfig.registerTable.mainPowerReg.enabled = false
        nbConfig.registerTable.tirePressureReg.enabled = false
        var configs: [String: Data] = [:]
        if let d = nbConfig.encodedData() { configs[NinebotTelemetrySession.pluginID] = d }

        let profile = VehicleProfile.template(
            name: "Yield Slowdown",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            controllerPluginID: LingboControllerDriver.pluginID,
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.controller, .vehicleHead],
                powerPriority: [.controller, .vehicleHead]
            ),
            pluginConfigs: configs
        )
        try NinebotCredentialStorage.save(makeCredential(peripheralID: nbID), profileID: profile.id, secretStore: secretStore)

        let nbResponder = SimulatedNinebotVehicleResponder(broker: broker)
        nbResponder.start(pollInterval: 0.005)
        defer { nbResponder.stop() }

        let nbSession = NinebotTelemetrySession(config: nbConfig)
        let router = CapabilityRouter()
        router.register(plugins: [nbSession])

        nbSession.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        defer { nbSession.stop() }

        // Wait until Ninebot polls referenceSpeed (0x26) and power (0xBD)
        let polledBeforeYield = await AsyncPoller.waitUntil(timeout: 6.0, pollInterval: 0.02) {
            let reads = nbResponder.receivedRegisterReads
            return reads.contains(where: { $0.register == 0x26 }) && reads.contains(where: { $0.register == 0xBD })
        }
        XCTAssertTrue(polledBeforeYield, "Expected Ninebot to poll 0x26 and 0xBD when no controller owns speed/power")

        // Now Lingbo controller takes over speed & power via FieldArbiter + CapabilityRouter
        let hub = TelemetryHub()
        let now = ProcessInfo.processInfo.systemUptime
        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: LingboControllerDriver.pluginID, displayLabel: "凌博 FOC")
        hub.publish(TelemetryObservation(origin: ctrlOrigin, observedUptime: now, speedKmh: 35.0, powerWatts: 1100.0))
        let produced = hub.produceSnapshot(profile: profile, nowUptime: now)
        XCTAssertEqual(produced.ownership[.speed]?.domain, .controller)
        XCTAssertEqual(produced.ownership[.power]?.domain, .controller)

        router.notifyFieldOwnership(produced.ownership)
        // Give Ninebot bleQueue time to absorb yield notification & complete any in-flight register
        try await Task.sleep(nanoseconds: 800_000_000)

        let baselineReads = nbResponder.receivedRegisterReads.count
        let baselineBatteryReads = nbResponder.receivedRegisterReads.filter { $0.register == 0xB5 }.count

        // Wait for additional poll cycle(s) after yield
        let polledBatteryAfter = await AsyncPoller.waitUntil(timeout: 3.5, pollInterval: 0.05) {
            nbResponder.receivedRegisterReads.filter { $0.register == 0xB5 }.count > baselineBatteryReads
        }
        XCTAssertTrue(polledBatteryAfter, "Ninebot should continue polling battery (0xB5) after yielding speed/power")

        let postYieldReads = Array(nbResponder.receivedRegisterReads.dropFirst(baselineReads))
        XCTAssertFalse(postYieldReads.contains(where: { $0.register == 0x26 }), "Ninebot should skip 0x26 referenceSpeed after controller takeover")
        XCTAssertFalse(postYieldReads.contains(where: { $0.register == 0xBD }), "Ninebot should skip 0xBD power after controller takeover")
    }

    // MARK: - E2E_T3_08 (F17, F21, F32, F33)

    func test_E2E_T3_08_DisplayWakeCoordinatorPlusNinebot0x230x71Plus5013Probe() async throws {
        let broker = MockBLERadioBroker()
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger()
        let nbID = UUID()
        configureNinebotMockPeripheral(on: broker, peripheralID: nbID)

        var nbConfig = NinebotVehicleConfig.preset(.twoWheeler)
        nbConfig.boundPeripheralID = nbID
        nbConfig.tftWakeEnabled = true
        var configs: [String: Data] = [:]
        if let d = nbConfig.encodedData() { configs[NinebotTelemetrySession.pluginID] = d }

        let profile = VehicleProfile.template(
            name: "Wake + 5013 Probe",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            displayPluginID: NinebotDisplayPlugin.pluginID,
            pluginConfigs: configs
        )
        try NinebotCredentialStorage.save(makeCredential(peripheralID: nbID), profileID: profile.id, secretStore: secretStore)

        let nbResponder = SimulatedNinebotVehicleResponder(broker: broker)
        nbResponder.start(pollInterval: 0.005)
        defer { nbResponder.stop() }

        let nbSession = NinebotTelemetrySession(config: nbConfig)
        let coordinator = DisplayWakeCoordinator(bootAnimationDelaySeconds: 2.0, cooldownSeconds: 4.0, maxAttemptsPerCycle: 5)
        let router = CapabilityRouter(wakeCoordinator: coordinator)
        router.register(plugins: [nbSession])

        nbSession.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        defer { nbSession.stop() }

        let authed = await AsyncPoller.waitUntil(timeout: 5.0) { nbSession.isAuthenticated }
        XCTAssertTrue(authed)

        // Power session requires uptime > 0 and 2.0s boot animation delay
        coordinator.beginPowerSession(at: 100.0)
        XCTAssertFalse(router.requestDisplayWake(modeID: "standard", reason: .autoRidePowerOn, nowUptime: 101.0))
        XCTAssertTrue(router.requestDisplayWake(modeID: "standard", reason: .autoRidePowerOn, nowUptime: 102.5))

        let woke = await AsyncPoller.waitUntil(timeout: 3.0) {
            nbSession.displayWakeState.isActive && nbResponder.tftStartModes == [0x01]
        }
        XCTAssertTrue(woke)

        // Keepalive probe from vehicle 0x23:0x71 idx=0x30
        XCTAssertTrue(nbResponder.sendTFTKeepaliveProbe())
        let keepaliveAcked = await AsyncPoller.waitUntil(timeout: 2.0) {
            nbSession.tftKeepaliveReplies >= 1 && nbResponder.tftKeepaliveCount >= 1
        }
        XCTAssertTrue(keepaliveAcked)

        // LocalNetworkMonitor + NinebotDisplayPlugin UDP 5013 probeReachability against loopback echo socket
        let netMonitor = LocalNetworkMonitor(probe: {
            NetworkInterfaceProbeResult(wifiIP: "192.168.1.42", fallbackIP: nil, allIPv4Addresses: ["192.168.1.42"])
        })
        let netCtx = netMonitor.refreshNowSync()
        XCTAssertEqual(netCtx.preferredLocalIP, "192.168.1.42")

        let displayPlugin = NinebotDisplayPlugin(config: NinebotDisplayConfig(model: .fiveInch, targetIPOverride: "127.0.0.1", allowReusePort: true))
        XCTAssertTrue(displayPlugin.matchesNetworkContext(netCtx))

        // Open an unconnected UDP responder on 127.0.0.1:5013 so probeReachability receives a genuine echo reply
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        XCTAssertGreaterThanOrEqual(fd, 0)
        defer { if fd >= 0 { Darwin.close(fd) } }
        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = NinebotH264Packetizer.controlPort.bigEndian
        _ = "127.0.0.1".withCString { inet_pton(AF_INET, $0, &addr.sin_addr) }
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        XCTAssertEqual(bound, 0)
        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 { _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK) }

        let echoTask = Task<Data?, Never> {
            var buf = [UInt8](repeating: 0, count: 256)
            let deadline = Date().addingTimeInterval(1.0)
            while Date() < deadline && !Task.isCancelled {
                var senderAddr = sockaddr_in()
                var senderLen = socklen_t(MemoryLayout<sockaddr_in>.size)
                let n = withUnsafeMutablePointer(to: &senderAddr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                        Darwin.recvfrom(fd, &buf, buf.count, 0, sa, &senderLen)
                    }
                }
                if n > 0 {
                    let pkt = Data(buf.prefix(n))
                    _ = withUnsafePointer(to: &senderAddr) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                            pkt.withUnsafeBytes { raw in
                                Darwin.sendto(fd, raw.baseAddress, raw.count, 0, sa, senderLen)
                            }
                        }
                    }
                    return pkt
                }
                try? await Task.sleep(nanoseconds: 10_000_000)
            }
            return nil
        }

        let probeConfig = DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: NinebotDashboardModel.fiveInch.screenProfile,
            allowReusePort: true
        )
        let reachable = await displayPlugin.probeReachability(context: netCtx, config: probeConfig)
        let receivedHB = await echoTask.value
        XCTAssertTrue(reachable)
        XCTAssertEqual(receivedHB, NinebotH264Packetizer.heartbeat(counter: 1))
    }

    // MARK: - E2E_T3_09 (F22, F23, F30)

    func test_E2E_T3_09_AutoRidePowerOffGracePlusHTTPPreviewServerLiveControl() async throws {
        var autoRide = AutoRideSessionController()
        let recorder = TripRecorder()
        let profile = VehicleProfile.template(
            name: "Grace + HTTP",
            autoRide: AutoRidePolicy(
                enabled: true,
                gracePeriodSeconds: 15,
                promotionMinSpeedKmh: 5.0,
                promotionSpeedDurationSec: 1.0,
                powerOffDebounceSeconds: 1.0,
                archiveMinDistanceKm: 0.02,
                archiveMinActiveSeconds: 5.0
            )
        )
        let origin = TelemetryOrigin(domain: .vehicleHead, pluginID: "vehicle.ninebot", displayLabel: "九号车机")
        let t0 = ProcessInfo.processInfo.systemUptime
        let snapOn = UnifiedRideSnapshot(
            uptime: t0,
            ownership: FieldOwnershipMap(owners: [.speed: origin]),
            speedKmh: 28.0,
            powerWatts: 500.0
        )

        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t0,
            policy: profile.autoRide,
            powerEvidences: [PowerEvidence(origin: origin, state: .on, tier: .ignitionSwitched, observedUptime: t0)],
            currentSpeedKmh: 28.0,
            currentPowerWatts: 500.0
        ))
        recorder.beginArmedPreBuffer(profile: profile)
        recorder.recordStep(snapshot: snapOn, profile: profile, phase: .armed, allowTripIntegration: true, allowGPSRecording: true, nowUptime: t0)

        // Tick in .armed starts promotion timer; subsequent tick >= 1.0s later promotes to .riding
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t0 + 0.5,
            policy: profile.autoRide,
            powerEvidences: [PowerEvidence(origin: origin, state: .on, tier: .ignitionSwitched, observedUptime: t0 + 0.5)],
            currentSpeedKmh: 28.0,
            currentPowerWatts: 500.0
        ))
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: t0 + 1.8,
            policy: profile.autoRide,
            powerEvidences: [PowerEvidence(origin: origin, state: .on, tier: .ignitionSwitched, observedUptime: t0 + 1.8)],
            currentSpeedKmh: 28.0,
            currentPowerWatts: 500.0
        ))
        XCTAssertEqual(autoRide.phase, .riding)
        recorder.commitArmedPreBuffer(profile: profile)

        for step in 1...8 {
            let u = t0 + 1.8 + Double(step) * 1.0
            recorder.recordStep(snapshot: snapOn, profile: profile, phase: .riding, allowTripIntegration: true, allowGPSRecording: true, nowUptime: u)
        }

        // Power off while stationary -> enters powerOffGrace after 1s debounce
        let tOff = t0 + 12.0
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: tOff,
            policy: profile.autoRide,
            powerEvidences: [PowerEvidence(origin: origin, state: .off, tier: .ignitionSwitched, observedUptime: tOff)],
            currentSpeedKmh: 0.0,
            currentPowerWatts: 0.0,
            tripDistanceKm: recorder.currentTripDistanceKm,
            tripActiveSeconds: recorder.currentTripActiveSeconds
        ))
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: tOff + 1.2,
            policy: profile.autoRide,
            powerEvidences: [PowerEvidence(origin: origin, state: .off, tier: .ignitionSwitched, observedUptime: tOff + 1.2)],
            currentSpeedKmh: 0.0,
            currentPowerWatts: 0.0,
            tripDistanceKm: recorder.currentTripDistanceKm,
            tripActiveSeconds: recorder.currentTripActiveSeconds
        ))
        guard case .powerOffGrace = autoRide.phase else {
            return XCTFail("Expected powerOffGrace, got \(autoRide.phase)")
        }

        let server = HTTPPreviewServer()
        let selectedTheme = LockedBox("cockpit")
        let triggeredActions = LockedBox<[String]>([])
        let readyPort = LockedBox<UInt16>(0)
        server.onReadyPort = { port in readyPort.set(port) }
        server.onSelectTheme = { theme in selectedTheme.set(theme) }
        server.onAction = { action in triggeredActions.withValue { $0.append(action) } }
        server.statusProvider = {
            HTTPPreviewServer.StatusPayload(
                theme: selectedTheme.get(),
                themeName: selectedTheme.get(),
                demoMode: false,
                speedKmh: 0.0,
                rpm: 0,
                powerWatts: 0.0,
                voltage: 52.0,
                current: 0.0,
                batteryPercent: 80.0,
                ecuTempC: 28,
                motorTempC: 35,
                source: "九号车机",
                bleStatus: "grace",
                streamStatus: "standby",
                dashboardConnected: false,
                rttMs: nil,
                streamFPS: 0,
                circumferenceMeters: profile.calibration.circumferenceMeters
            )
        }
        server.start(port: 0)
        defer { server.stop() }

        let bound = await AsyncPoller.waitUntil(timeout: 3.0) { readyPort.get() > 0 }
        XCTAssertTrue(bound)
        let port = readyPort.get()

        let htmlResp = try await HTTPClientHelper.get(port: port, path: "/")
        XCTAssertEqual(htmlResp.statusCode, 200)
        let token = try XCTUnwrap(HTTPClientHelper.extractSessionToken(fromHTML: htmlResp.bodyString ?? ""))

        let themeResp = try await HTTPClientHelper.post(port: port, path: "/api/theme?name=hyper", token: token)
        XCTAssertEqual(themeResp.statusCode, 200)

        let actionResp = try await HTTPClientHelper.post(port: port, path: "/api/action?name=archive_now", token: token)
        XCTAssertEqual(actionResp.statusCode, 200)

        let gotCallbacks = await AsyncPoller.waitUntil(timeout: 2.0) {
            selectedTheme.get() == "hyper" && triggeredActions.get().contains("archive_now")
        }
        XCTAssertTrue(gotCallbacks)

        let archiveActions = autoRide.triggerArchiveNow(
            distanceKm: recorder.currentTripDistanceKm,
            activeSeconds: recorder.currentTripActiveSeconds,
            policy: profile.autoRide,
            archiveNotificationEnabled: true
        )
        XCTAssertEqual(autoRide.phase, .idle)
        XCTAssertTrue(archiveActions.contains(.archiveTrip(notifyUser: true)))
    }
}
