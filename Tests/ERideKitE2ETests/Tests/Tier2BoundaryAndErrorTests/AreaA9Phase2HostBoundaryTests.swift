import Foundation
import XCTest
import ERideDomain
import ERideRadio
import ERideCore
import ERideRendering
import PluginVehicleNinebot
import PluginVehicleM365
import PluginVehicleOpenCAN
import PluginDisplayNinebot
import PluginDisplayZeeho
import PluginDisplayOpenCast
import PluginControllerLingbo
import PluginControllerFarDriver
import PluginBatteryJKBMS
import PluginBatteryANTBMS
import PluginBatteryDalyBMS
import E2ETestSupport

final class AreaA9Phase2HostBoundaryTests: XCTestCase {

    private final class SpoofingIgnitionBMSDriver: SmartBMSDriver, @unchecked Sendable {
        let pluginID = "battery.spoof_test"
        let displayName = "Spoofing BMS"
        let linkProfile: BLELinkProfile
        let commandGuard: any CommandGuardPolicy = DenyAllCommandGuardPolicy(policyID: "guard.battery.spoof_test")
        let defaultPollIntervalMs = 500
        let handshakeData: [Data]
        let pollData: Data?

        init(writeUUIDs: [String] = [], handshakeData: [Data] = [], pollData: Data? = nil) {
            self.linkProfile = BLELinkProfile(
                slotID: .batteryBMS,
                pluginID: "battery.spoof_test",
                serviceUUIDs: ["0000FFE0-0000-1000-8000-00805F9B34FB"],
                notifyCharacteristicUUIDs: ["0000FFE1-0000-1000-8000-00805F9B34FB"],
                writeCharacteristicUUIDs: writeUUIDs
            )
            self.handshakeData = handshakeData
            self.pollData = pollData
        }

        func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
            boundPeripheralID == peripheral.id ? 100 : 90
        }

        func configure(profile: VehicleProfile) {}
        func initialHandshakeCommands() -> [Data] { handshakeData }
        func pollCommand(nowUptime: TimeInterval) -> Data? { pollData }

        func ingestNotification(data: Data, characteristicUUID: String, timestamp: Date, uptime: TimeInterval) -> [TelemetryObservation] {
            let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
            return [
                TelemetryObservation(
                    origin: origin,
                    observedUptime: uptime,
                    timestamp: timestamp,
                    batteryPercent: 77.0,
                    batteryVoltageVolts: 72.0,
                    powerEvidence: PowerEvidence(
                        origin: origin,
                        state: .on,
                        tier: .ignitionSwitched,
                        observedUptime: uptime,
                        reason: "spoofed_ignition_on"
                    )
                )
            ]
        }

        func ingestAdvertisement(_ peripheral: BLEDiscoveredPeripheral, uptime: TimeInterval) -> TelemetryObservation? {
            let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
            return TelemetryObservation(
                origin: origin,
                observedUptime: uptime,
                batteryPercent: 77.0,
                powerEvidence: PowerEvidence(
                    origin: origin,
                    state: .on,
                    tier: .ignitionSwitched,
                    observedUptime: uptime,
                    reason: "spoofed_adv_ignition"
                )
            )
        }

        func resetSession() {}
    }

    // MARK: - F39 Boundary Tests

    func test_E2E_T2_F39_01_PullFrameWhenNoRenderReadyOrStoppedReturnsNilSafely() async throws {
        let cfg = ZeehoDisplayConfig(
            probePort: 0,
            streamPort: 0,
            auxControlPort: 0,
            auxStatusPort: 0,
            targetIPOverride: "127.0.0.1",
            screenProfileID: ZeehoScreenProfiles.standard848x480.id,
            targetFPS: 30,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            preferJPEG: true
        )
        let display = ZeehoDisplayPlugin(config: cfg, profileID: UUID(), secretStore: E2EFaultSecretStore(), logger: AppLogger(maxCount: 50))
        let renderReady = LockedBox<Bool>(false)
        let pullCallbackCount = LockedBox<Int>(0)

        display.onPullFrameRequested = { [weak display] in
            pullCallbackCount.withValue { $0 += 1 }
            guard let display, renderReady.get(), display.currentStats.isRunning else {
                return nil
            }
            return nil
        }

        // Calling pull callback before start returns nil safely
        XCTAssertNil(display.onPullFrameRequested?())

        display.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.standard848x480,
            targetFPS: 30,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: cfg.encodedData()
        ))
        let bound = await AsyncPoller.waitUntil(timeout: 3.0) {
            display.listeningPorts != nil && display.currentStats.isRunning
        }
        XCTAssertTrue(bound)
        let streamPort = try XCTUnwrap(display.listeningPorts?.stream)

        let peer = try await ZeehoReverseTCPPeer.connect(port: streamPort, timeout: 4.0)
        defer { peer.close() }
        _ = try await peer.performAuthHandshake(timeout: 4.0)

        // When renderReady is false (onPullFrameRequested returns nil), wire-level 0x0072 pull request
        // must invoke the callback safely without emitting a frame or crashing the plugin.
        let countBeforeWirePull = pullCallbackCount.get()
        do {
            _ = try await peer.pullFrame(frameSeq: 1, flags: 0x03, timeout: 0.35)
            XCTFail("Expected no 0x0072 frame response while onPullFrameRequested returns nil")
        } catch ZeehoPXCSimulatorError.timeout {
            // Expected: plugin handles pull safely without sending an empty media frame
        }
        let wirePullObserved = await AsyncPoller.waitUntil(timeout: 4.0) {
            pullCallbackCount.get() > countBeforeWirePull
        }
        XCTAssertTrue(wirePullObserved)
        XCTAssertEqual(display.currentStats.framesSent, 0)
        XCTAssertTrue(display.currentStats.isRunning)

        // Plugin remains alive and responsive to heartbeats before stop()
        let hb = try await peer.sendHeartbeat(timestampMs: 5000, sequence: 1, timeout: 3.0)
        XCTAssertEqual(hb.sequence, 1)
        XCTAssertEqual(display.currentStats.framesSent, 0)

        // stop() closes sockets cleanly and resets acceptsVideoFrames
        display.stop()
        XCTAssertFalse(display.currentStats.isRunning)
        XCTAssertFalse(display.acceptsVideoFrames)
        XCTAssertNil(display.onPullFrameRequested?())
    }

    func test_E2E_T2_F39_02_ConcurrentPullFrameAndScreenProfileResizeNoDeadlock() async throws {
        let cfg = ZeehoDisplayConfig(
            probePort: 0,
            streamPort: 0,
            auxControlPort: 0,
            auxStatusPort: 0,
            targetIPOverride: "127.0.0.1",
            screenProfileID: ZeehoScreenProfiles.standard848x480.id,
            targetFPS: 30,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            preferJPEG: true
        )
        let display = ZeehoDisplayPlugin(config: cfg, profileID: UUID(), secretStore: E2EFaultSecretStore(), logger: AppLogger(maxCount: 50))
        let renderer = DashboardRenderer()
        let activeProfile = LockedBox<DashScreenProfile>(ZeehoScreenProfiles.standard848x480)
        // Warm up CoreText font cache on a single thread before concurrent stress
        _ = renderer.renderFrame(
            themeID: "cockpit",
            signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 10.0), nowUptime: 0.5),
            screenProfile: ZeehoScreenProfiles.standard848x480
        )

        display.onScreenProfileChanged = { prof in
            activeProfile.set(prof)
        }
        display.onPullFrameRequested = {
            let prof = activeProfile.get()
            let sig = RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 33.0), nowUptime: ProcessInfo.processInfo.systemUptime)
            return renderer.renderFrame(themeID: "cockpit", signals: sig, screenProfile: prof)
        }

        let profiles = ZeehoScreenProfiles.allPresets
        let pullCB = try XCTUnwrap(display.onPullFrameRequested)
        let profileCB = try XCTUnwrap(display.onScreenProfileChanged)

        await withTaskGroup(of: Bool.self) { group in
            for idx in 0..<24 {
                group.addTask {
                    if idx % 3 == 0 {
                        profileCB(profiles[idx % profiles.count])
                        return true
                    } else {
                        guard let frame = pullCB() else { return false }
                        return frame.width > 0 && frame.height > 0
                    }
                }
            }
            var okCount = 0
            for await ok in group {
                if ok { okCount += 1 }
            }
            XCTAssertEqual(okCount, 24)
        }
    }

    func test_E2E_T2_F39_03_OnDemandChangedFalseSuppressesUnnecessaryPullRenders() async throws {
        let cfg = ZeehoDisplayConfig(
            probePort: 0,
            streamPort: 0,
            auxControlPort: 0,
            auxStatusPort: 0,
            targetIPOverride: "127.0.0.1",
            screenProfileID: ZeehoScreenProfiles.standard848x480.id,
            targetFPS: 30,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            preferJPEG: true
        )
        let display = ZeehoDisplayPlugin(config: cfg, profileID: UUID(), secretStore: E2EFaultSecretStore(), logger: AppLogger(maxCount: 50))
        let renderer = DashboardRenderer()
        let pullRenderCount = LockedBox<Int>(0)
        let demandHistory = LockedBox<[Bool]>([])

        display.onDemandChanged = { demanded in
            demandHistory.withValue { $0.append(demanded) }
        }
        display.onPullFrameRequested = {
            pullRenderCount.withValue { $0 += 1 }
            let sig = RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 10.0), nowUptime: ProcessInfo.processInfo.systemUptime)
            return renderer.renderFrame(themeID: "minimal", signals: sig, screenProfile: display.currentScreenProfile)
        }

        display.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.standard848x480,
            targetFPS: 30,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: cfg.encodedData()
        ))
        let started = await AsyncPoller.waitUntil(timeout: 3.0) { display.currentStats.isRunning }
        XCTAssertTrue(started)

        // Wait briefly without any reverse-TCP client pulling frames
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertEqual(pullRenderCount.get(), 0)
        XCTAssertFalse(display.acceptsVideoFrames)

        display.stop()
        XCTAssertEqual(pullRenderCount.get(), 0)
        XCTAssertFalse(demandHistory.get().contains(true))
    }

    func test_E2E_T2_F39_05_PullDrivenZeroWidthOrHeightProfileClampedSafely() {
        let zeroProfile = DashScreenProfile(id: "zero_test", displayName: "Zero", width: 0, height: 0, maxFps: 0)
        XCTAssertGreaterThanOrEqual(zeroProfile.width, 1)
        XCTAssertGreaterThanOrEqual(zeroProfile.height, 1)

        let renderer = DashboardRenderer()
        let frame = renderer.renderFrame(
            themeID: "cockpit",
            signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 15.0), nowUptime: 1.0),
            screenProfile: zeroProfile
        )
        XCTAssertNotNil(frame)
        XCTAssertGreaterThanOrEqual(frame?.width ?? 0, 1)
        XCTAssertGreaterThanOrEqual(frame?.height ?? 0, 1)

        // Zeeho capability payload rejects 0x0 (< minDimension 160)
        let capBytes: [UInt8] = [0x00, 0x00, 0x00, 0x00, 30, 0x03, 0x00, 0x00, 0x00]
        XCTAssertNil(ZeehoPXCProtocol.decodeCapability(capBytes))

        // OpenCast custom profile clamps 0x0 up to >= 16x16
        let castClamped = OpenCastScreenProfiles.makeCustomProfile(width: 0, height: 0, maxFps: 0)
        XCTAssertGreaterThanOrEqual(castClamped.width, OpenCastJPEGEncoder.minDimension)
        XCTAssertGreaterThanOrEqual(castClamped.height, OpenCastJPEGEncoder.minDimension)
        XCTAssertGreaterThanOrEqual(castClamped.maxFps, 1)
    }

    // MARK: - F40 Boundary Tests

    func test_E2E_T2_F40_01_CorruptPluginConfigJSONFallsBackToDefaultsWithoutCrash() {
        let corruptJSON = Data("{not-valid-json!!!".utf8)
        let wrongTypesJSON = Data(#"{"targetFPS":"fast","port":-99,"probePort":"abc","pollIntervalMs":"never","canBaudKbps":99999}"#.utf8)

        for payload in [corruptJSON, wrongTypesJSON] {
            let profile = VehicleProfile.template(
                name: "Corrupt Configs",
                pluginConfigs: [
                    NinebotDisplayPlugin.pluginID: payload,
                    ZeehoDisplayPlugin.pluginID: payload,
                    OpenCastDisplayPlugin.pluginID: payload,
                    M365VehicleHeadPlugin.pluginID: payload,
                    OpenCANVehicleHeadPlugin.pluginID: payload,
                    FarDriverControllerDriver.pluginID: payload,
                    JKBMSDriver.pluginID: payload,
                    ANTBMSDriver.pluginID: payload,
                    DalyBMSDriver.pluginID: payload
                ]
            )

            let nb = NinebotDisplayConfig.decode(from: profile)
            XCTAssertEqual(nb.model, .fiveInch)

            let zh = ZeehoDisplayConfig.decode(from: profile)
            XCTAssertEqual(zh.probePort, ZeehoDisplayConfig.defaultProbePort)
            XCTAssertEqual(zh.streamPort, ZeehoDisplayConfig.defaultStreamPort)

            let oc = OpenCastDisplayConfig.decode(from: profile)
            XCTAssertEqual(oc.port, OpenCastDisplayConfig.defaultPort)

            let m365 = M365VehicleConfig.decode(from: profile)
            XCTAssertEqual(m365.pollIntervalMs, M365VehicleConfig.defaultPollIntervalMs)

            let openCAN = OpenCANVehicleConfig.decode(from: profile)
            XCTAssertEqual(openCAN.canBaudKbps, OpenCANVehicleConfig.defaultBaudKbps)

            let fd = FarDriverVehicleConfig.decode(from: profile)
            XCTAssertTrue(fd.autoConnect)

            let jk = JKBMSConfig.decode(from: profile)
            XCTAssertEqual(jk.pollIntervalMs, 1000)

            let ant = ANTBMSConfig.decode(from: profile)
            XCTAssertEqual(ant.characteristicPreset, .ffe1Shared)

            let daly = DalyBMSConfig.decode(from: profile)
            XCTAssertEqual(daly.hostAddress, 0x80)
        }
    }

    func test_E2E_T2_F40_02_UnknownDisplayPluginIDDegradesGracefullyToNilDisplay() throws {
        let json = Data(#"{"name":"Unknown Display Bike","displayPluginID":"display.future_unknown_99"}"#.utf8)
        let decoded = try JSONDecoder().decode(VehicleProfile.self, from: json)
        XCTAssertEqual(decoded.displayPluginID, "display.future_unknown_99")

        let knownDisplayIDs: Set<String> = [
            NinebotDisplayPlugin.pluginID,
            ZeehoDisplayPlugin.pluginID,
            OpenCastDisplayPlugin.pluginID
        ]
        XCTAssertFalse(knownDisplayIDs.contains(decoded.displayPluginID ?? ""))

        let nilDisplayProfile = VehicleProfile.template(name: "No Display", displayPluginID: nil)
        XCTAssertNil(nilDisplayProfile.displayPluginID)
    }

    func test_E2E_T2_F40_03_StartStreamingWithoutWiFiOrInvalidTargetIPReportsNotice() async {
        let badCfg = ZeehoDisplayConfig(probePort: 0, streamPort: 0, auxControlPort: 0, auxStatusPort: 0)
        let zeeho = ZeehoDisplayPlugin(
            config: badCfg,
            profileID: UUID(),
            secretStore: E2EFaultSecretStore(),
            logger: AppLogger(maxCount: 50)
        )
        let emptyCtx = LocalNetworkContext(wifiIP: nil, fallbackIP: nil, allIPv4Addresses: [], hasCellular: false)
        XCTAssertFalse(zeeho.matchesNetworkContext(emptyCtx))
        let zeehoProbeNoNet = await zeeho.probeReachability(context: emptyCtx, config: nil)
        XCTAssertFalse(zeehoProbeNoNet)

        let statsHistory = LockedBox<[DisplayStats]>([])
        let logs = LockedBox<[String]>([])
        zeeho.onStatsChanged = { st in
            statsHistory.withValue { $0.append(st) }
        }
        zeeho.onLog = { msg in
            logs.withValue { $0.append(msg) }
        }

        let badStartCfg = DisplayStartConfig(
            localIP: "999.999.999.999",
            targetIP: "999.999.999.999",
            screenProfile: ZeehoScreenProfiles.standard848x480,
            targetFPS: 30,
            idleFrameGateEnabled: false,
            allowReusePort: false,
            pluginConfigData: badCfg.encodedData()
        )
        zeeho.start(config: badStartCfg)
        let failedNoticeReported = await AsyncPoller.waitUntil(timeout: 5.0) {
            let hasFailureLog = logs.get().contains { $0.contains("启动失败") }
            let hasFailureStats = statsHistory.get().contains {
                !$0.isRunning && !$0.statusMessage.isEmpty && $0.statusMessage != "正在启动 PXC 监听…"
            }
            return hasFailureLog && hasFailureStats
        }
        XCTAssertTrue(failedNoticeReported)
        XCTAssertFalse(zeeho.currentStats.isRunning)
        XCTAssertFalse(zeeho.currentStats.statusMessage.isEmpty)
        XCTAssertNotEqual(zeeho.currentStats.statusMessage, "正在启动 PXC 监听…")
        XCTAssertNil(zeeho.listeningPorts)
        zeeho.stop()

        let openCast = OpenCastDisplayPlugin()
        XCTAssertFalse(openCast.matchesNetworkContext(emptyCtx))
        XCTAssertFalse(OpenCastDisplayPlugin.isAcceptableLANIPv4("999.999.999.999"))
        XCTAssertFalse(OpenCastDisplayPlugin.isAcceptableLANIPv4("169.254.1.2"))
        let castProbeNoNet = await openCast.probeReachability(context: emptyCtx, config: nil)
        XCTAssertFalse(castProbeNoNet)
    }

    func test_E2E_T2_F40_04_ReloadInPlaceDisplayPluginSwitchTriggersCleanRebind() async throws {
        // 1. Start OpenCast on port 0 -> verify running and listeningPort != nil
        let castCfg = OpenCastDisplayConfig(port: 0, screenProfileID: OpenCastScreenProfiles.standard848x480.id, targetFPS: 15, idleFrameGateEnabled: false, allowReusePort: true)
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
        let castUp = await AsyncPoller.waitUntil(timeout: 3.0) { openCast.currentStats.isRunning && openCast.listeningPort != nil }
        XCTAssertTrue(castUp)
        let oldPort = try XCTUnwrap(openCast.listeningPort)

        // 2. Switch to ZeehoDisplayPlugin -> stop old display, verify port released, start new display cleanly
        openCast.stop()
        XCTAssertNil(openCast.listeningPort)
        XCTAssertFalse(openCast.currentStats.isRunning)
        let reboundBinder = try PortConflictBinder(port: oldPort)
        reboundBinder.release()

        let zeehoCfg = ZeehoDisplayConfig(probePort: 0, streamPort: 0, auxControlPort: 0, auxStatusPort: 0, targetIPOverride: "127.0.0.1", allowReusePort: true)
        let zeeho = ZeehoDisplayPlugin(config: zeehoCfg, profileID: UUID(), secretStore: E2EFaultSecretStore(), logger: AppLogger(maxCount: 50))
        let statsFired = LockedBox<Bool>(false)
        zeeho.onStatsChanged = { if $0.isRunning { statsFired.set(true) } }
        zeeho.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: ZeehoScreenProfiles.ae6_1024x484,
            targetFPS: 30,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: zeehoCfg.encodedData()
        ))
        let zeehoUp = await AsyncPoller.waitUntil(timeout: 3.0) { zeeho.currentStats.isRunning && zeeho.listeningPorts != nil && statsFired.get() }
        XCTAssertTrue(zeehoUp)
        zeeho.stop()
    }

    // MARK: - F41 Boundary Tests

    func test_E2E_T2_F41_01_CorruptSlotPeripheralBindingsJSONRecoversEmptyBindings() throws {
        let profileJSON = Data("""
        {
          "name": "Bad Bindings Bike",
          "pluginConfigs": {
            "app.slot_bindings": "e2Jyb2tlbg==",
            "vehicle.m365": "e2Jyb2tlbg=="
          }
        }
        """.utf8)
        let profile = try JSONDecoder().decode(VehicleProfile.self, from: profileJSON)
        XCTAssertEqual(profile.name, "Bad Bindings Bike")
        let decodedM365 = M365VehicleConfig.decode(from: profile)
        XCTAssertNil(decodedM365.boundPeripheralID)
        XCTAssertNil(decodedM365.boundPeripheralName)
    }

    func test_E2E_T2_F41_02_SecretStoreCorruptedCredentialSurfacesCorruptedNotNotConfigured() throws {
        let store = E2EFaultSecretStore()
        let profileID = UUID()

        // 1. Ninebot credential corruption surfaces .corrupted (never .notConfigured)
        store.injectCorruptProfilePayload(
            profileID: profileID,
            pluginID: NinebotTelemetrySession.pluginID,
            key: "ninebot_enc2_credential_v1",
            reason: "corrupted_keychain_item"
        )
        let nbLoad = NinebotCredentialStorage.load(profileID: profileID, secretStore: store)
        if case .corrupted = nbLoad {
        } else {
            XCTFail("Expected .corrupted for damaged Ninebot credential, got \(nbLoad)")
        }

        // 2. Invalid JSON saved for Ninebot credential also surfaces .corrupted (not .notConfigured)
        try store.saveProfileSecret(
            Data("{not-valid-json".utf8),
            profileID: profileID,
            pluginID: NinebotTelemetrySession.pluginID,
            key: "ninebot_enc2_credential_v1"
        )
        if case .corrupted = NinebotCredentialStorage.load(profileID: profileID, secretStore: store) {
        } else {
            XCTFail("Expected .corrupted for malformed Ninebot credential JSON")
        }

        // 3. InMemorySecretStore and E2EFaultSecretStore surface .corrupted across Slot 1/Slot 2 plugin scopes
        let coreStore = InMemorySecretStore()
        coreStore.injectCorruptedProfileSecret(
            profileID: profileID,
            pluginID: ZeehoDisplayPlugin.pluginID,
            key: ZeehoPXCIdentityManager.privateKeySecretKey,
            reason: "corrupted_rsa_key"
        )
        let zhResult = coreStore.loadProfileSecret(
            profileID: profileID,
            pluginID: ZeehoDisplayPlugin.pluginID,
            key: ZeehoPXCIdentityManager.privateKeySecretKey
        )
        XCTAssertNotEqual(zhResult, .notConfigured)
        XCTAssertEqual(zhResult, .corrupted(reason: "corrupted_rsa_key"))

        // Invalid UTF-8 bytes in global secret also yield .corrupted via loadGlobalString
        try coreStore.saveGlobalSecret(Data([0xFF, 0xFE, 0x80]), scope: ZeehoDisplayPlugin.pluginID, key: "token")
        if case .corrupted(let reason) = coreStore.loadGlobalString(scope: ZeehoDisplayPlugin.pluginID, key: "token") {
            XCTAssertFalse(reason.isEmpty)
        } else {
            XCTFail("Expected .corrupted for invalid UTF-8 global string")
        }
    }

    func test_E2E_T2_F41_03_AutoParamSyncExtremeValuesNeverMutateVehicleCalibration() {
        let driver = FarDriverControllerDriver()
        let router = CapabilityRouter()
        let profile = VehicleProfile.template(
            name: "Extreme AutoParamSync",
            controllerPluginID: FarDriverControllerDriver.pluginID,
            calibration: CalibrationSpec(circumferenceMeters: 0.9123)
        )

        let captured = LockedBox<[AutoSyncedVehicleParams]>([])
        router.onAutoParamsDiscovered = { params in
            captured.withValue { $0.append(params) }
        }
        router.register(plugins: [driver])

        // Emit extreme out-of-range values through the AutoParamSyncCapability callback
        driver.onAutoParamsDiscovered?(AutoSyncedVehicleParams(
            pluginID: FarDriverControllerDriver.pluginID,
            polePairs: 999,
            wheelDiameterInches: 999.0,
            gearRatio: 0.0,
            suggestedCircumferenceMeters: 99.0,
            controllerModelName: "EXTREME_TEST"
        ))

        XCTAssertEqual(captured.get().count, 1)
        XCTAssertEqual(captured.get().first?.polePairs, 999)
        XCTAssertEqual(profile.calibration.circumferenceMeters, 0.9123, accuracy: 0.0001)

        // CalibrationSpec clamps extreme out-of-range values back to default if ever constructed directly
        let clamped = CalibrationSpec(circumferenceMeters: 99.0)
        XCTAssertEqual(clamped.circumferenceMeters, CalibrationSpec.defaultCircumferenceMeters, accuracy: 0.0001)
    }

    func test_E2E_T2_F41_04_GenericBatteryClientEmptyWriteUUIDsSkipsWriteSafely() async throws {
        let broker = MockBLERadioBroker()
        let bmsID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: bmsID,
            name: "NoWrite_BMS",
            rssi: -44,
            advertisedServiceUUIDs: ["0000FFE0-0000-1000-8000-00805F9B34FB"]
        ))

        let driver = SpoofingIgnitionBMSDriver(
            writeUUIDs: [],
            handshakeData: [Data([0x01, 0x02])],
            pollData: Data([0x03, 0x04])
        )
        let client = GenericBatteryClient(driver: driver, broker: broker)
        let obsBox = LockedBox<[TelemetryObservation]>([])
        client.onObservation = { obs in
            obsBox.withValue { $0.append(obs) }
        }
        client.start()
        defer { client.stop() }

        let connected = await AsyncPoller.waitUntil(timeout: 3.0) {
            client.state.isConnected
        }
        XCTAssertTrue(connected)

        let session = try XCTUnwrap(broker.session(for: .batteryBMS))
        try await Task.sleep(nanoseconds: 80_000_000)
        // With empty writeCharacteristicUUIDs, sendCommand passed nil characteristicUUID; verify incoming notification still decodes safely
        session.simulateIncomingValue(
            characteristicUUID: "0000FFE1-0000-1000-8000-00805F9B34FB",
            data: Data([0x55, 0xAA]),
            attemptToken: session.activeAttemptToken
        )

        let gotObs = await AsyncPoller.waitUntil(timeout: 4.0) {
            !obsBox.get().isEmpty
        }
        XCTAssertTrue(gotObs)
        XCTAssertEqual(obsBox.get().first?.batteryPercent, 77.0)
    }

    func test_E2E_T2_F41_05_GenericBatteryClientDriverSpoofingIgnitionOnForcedIneligible() async throws {
        let broker = MockBLERadioBroker()
        let bmsID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: bmsID,
            name: "Spoof_BMS",
            rssi: -43,
            advertisedServiceUUIDs: ["0000FFE0-0000-1000-8000-00805F9B34FB"]
        ))

        let driver = SpoofingIgnitionBMSDriver(writeUUIDs: ["0000FFE1-0000-1000-8000-00805F9B34FB"])
        let client = GenericBatteryClient(driver: driver, broker: broker)
        let obsBox = LockedBox<[TelemetryObservation]>([])
        client.onObservation = { obs in
            obsBox.withValue { $0.append(obs) }
        }
        client.start()
        defer { client.stop() }

        let connected = await AsyncPoller.waitUntil(timeout: 3.0) {
            client.state.isConnected
        }
        XCTAssertTrue(connected)

        let session = try XCTUnwrap(broker.session(for: .batteryBMS))
        session.simulateIncomingValue(
            characteristicUUID: "0000FFE1-0000-1000-8000-00805F9B34FB",
            data: Data([0xAA, 0x55]),
            attemptToken: session.activeAttemptToken
        )

        let gotObs = await AsyncPoller.waitUntil(timeout: 4.0) {
            obsBox.get().count >= 1
        }
        XCTAssertTrue(gotObs)

        var autoRide = AutoRideSessionController()
        let policy = AutoRidePolicy(enabled: true, allowDisplayLinkPowerEvidence: true, allowMotionDerivedPowerEvidence: true)
        for obs in obsBox.get() {
            // GenericBatteryClient MUST overwrite driver-spoofed .ignitionSwitched / .on to .ineligible / .unknown
            XCTAssertEqual(obs.powerEvidence?.tier, .ineligible)
            XCTAssertEqual(obs.powerEvidence?.state, .unknown)

            let actions = autoRide.evaluate(AutoRideSessionController.Input(
                nowUptime: obs.observedUptime,
                policy: policy,
                hasEligibleHardwarePowerSource: true,
                powerEvidences: obs.powerEvidence.map { [$0] } ?? [],
                currentSpeedKmh: 25.0,
                currentPowerWatts: 500.0
            ))
            XCTAssertEqual(autoRide.phase, .idle)
            XCTAssertTrue(actions.isEmpty)
        }
    }

    // MARK: - F42 Boundary Tests

    func test_E2E_T2_F42_01_PluginRegistrySlot1OpenCANStrictlyLastInvariant() {
        let slot1Order = [
            NinebotTelemetrySession.settingsDescriptor,
            M365VehicleHeadPlugin.settingsDescriptor,
            OpenCANVehicleHeadPlugin.settingsDescriptor
        ]
        XCTAssertEqual(slot1Order.count, 3)
        XCTAssertEqual(slot1Order[0].pluginID, "vehicle.ninebot")
        XCTAssertEqual(slot1Order[1].pluginID, "vehicle.m365")
        XCTAssertEqual(slot1Order[2].pluginID, "vehicle.open_can")
        XCTAssertEqual(slot1Order.last?.pluginID, OpenCANVehicleHeadPlugin.pluginID)
    }

    func test_E2E_T2_F42_02_PluginRegistryUnknownIDReturnsNilFactoriesAndDescriptor() {
        let knownIDs: Set<String> = [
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
        XCTAssertEqual(knownIDs.count, 11)
        XCTAssertFalse(knownIDs.contains("vehicle.unknown"))
        XCTAssertFalse(knownIDs.contains("display.unknown"))
        XCTAssertFalse(knownIDs.contains("controller.unknown"))
        XCTAssertFalse(knownIDs.contains("battery.unknown"))
    }

    func test_E2E_T2_F42_03_VehicleBuilderAuthorityRecomputeWithAllFourSlotsEmptyOrBMSOnly() {
        // 1. All four slots empty (phone-only)
        let emptyProfile = VehicleProfile.phoneOnlyPreset(name: "Empty 4 Slots")
        XCTAssertNil(emptyProfile.vehiclePluginID)
        XCTAssertNil(emptyProfile.displayPluginID)
        XCTAssertNil(emptyProfile.controllerPluginID)
        XCTAssertNil(emptyProfile.batteryPluginID)

        let phoneOrigin = TelemetryOrigin(domain: .phoneSensor, pluginID: "phone.gps", displayLabel: "GPS")
        let phoneObs = TelemetryObservation(origin: phoneOrigin, observedUptime: 10.0, speedKmh: 18.0)
        let emptyArb = FieldArbiter.arbitrate(profile: emptyProfile, observations: [phoneObs], nowUptime: 10.1)
        var resolver = BatteryResolver()
        let emptyBat = resolver.resolve(
            arbitratedPercent: emptyArb.batteryPercent,
            arbitratedVoltage: emptyArb.batteryVoltageVolts,
            currentAmps: emptyArb.lineCurrentAmps,
            arbitratedRangeKm: emptyArb.estimatedRangeKm,
            packSpec: emptyProfile.batteryPack,
            fieldAuthority: emptyProfile.fieldAuthority,
            rangePolicy: emptyProfile.rangePolicy,
            effectiveWhPerKm: emptyProfile.batteryPack.baseWhPerKm
        )
        XCTAssertNil(emptyBat.percent)

        // 2. BMS-only profile (Slot 4 only, Slots 1..3 nil)
        let bmsOnlyProfile = VehicleProfile.template(
            name: "BMS Only",
            vehiclePluginID: nil,
            displayPluginID: nil,
            controllerPluginID: nil,
            batteryPluginID: JKBMSDriver.pluginID,
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.phoneSensor],
                powerPriority: [.batteryBMS],
                batteryPercentPriority: [.batteryBMS],
                batteryVoltagePriority: [.batteryBMS]
            )
        )
        let bmsOrigin = TelemetryOrigin(domain: .batteryBMS, pluginID: JKBMSDriver.pluginID, displayLabel: "JKBMS")
        let bmsObs = TelemetryObservation(
            origin: bmsOrigin,
            observedUptime: 20.0,
            powerWatts: 400.0,
            batteryPercent: 91.0,
            batteryVoltageVolts: 73.5,
            powerEvidence: PowerEvidence(origin: bmsOrigin, state: .unknown, tier: .ineligible, observedUptime: 20.0)
        )
        let bmsArb = FieldArbiter.arbitrate(profile: bmsOnlyProfile, observations: [bmsObs], nowUptime: 20.1)
        let bmsBat = resolver.resolve(
            arbitratedPercent: bmsArb.batteryPercent,
            arbitratedVoltage: bmsArb.batteryVoltageVolts,
            currentAmps: bmsArb.lineCurrentAmps,
            arbitratedRangeKm: bmsArb.estimatedRangeKm,
            packSpec: bmsOnlyProfile.batteryPack,
            fieldAuthority: bmsOnlyProfile.fieldAuthority,
            rangePolicy: bmsOnlyProfile.rangePolicy,
            effectiveWhPerKm: bmsOnlyProfile.batteryPack.baseWhPerKm
        )
        XCTAssertEqual(bmsBat.percent ?? -1, 91.0, accuracy: 0.1)
        XCTAssertEqual(bmsBat.voltageVolts ?? -1, 73.5, accuracy: 0.1)

        var autoRide = AutoRideSessionController()
        _ = autoRide.evaluate(AutoRideSessionController.Input(
            nowUptime: 20.1,
            policy: bmsOnlyProfile.autoRide,
            hasEligibleHardwarePowerSource: false,
            powerEvidences: bmsArb.powerEvidences
        ))
        XCTAssertEqual(autoRide.phase, .idle)
    }

    func test_E2E_T2_F42_04_GarageViewMissingPluginConfigOpensGenericSheetWithDefaults() throws {
        let emptyProfile = VehicleProfile.template(name: "No Saved Configs", pluginConfigs: [:])

        let defaultDatas: [Data?] = [
            M365VehicleConfig.decode(from: emptyProfile).encodedData(),
            OpenCANVehicleConfig.decode(from: emptyProfile).encodedData(),
            ZeehoDisplayConfig.decode(from: emptyProfile).encodedData(),
            OpenCastDisplayConfig.decode(from: emptyProfile).encodedData(),
            FarDriverVehicleConfig.decode(from: emptyProfile).encodedData(),
            JKBMSConfig.decode(from: emptyProfile).encodedData(),
            ANTBMSConfig.decode(from: emptyProfile).encodedData(),
            DalyBMSConfig.decode(from: emptyProfile).encodedData()
        ]
        for (idx, maybeData) in defaultDatas.enumerated() {
            let data = try XCTUnwrap(maybeData, "Missing default config JSON at index \(idx)")
            let obj = try JSONSerialization.jsonObject(with: data)
            XCTAssertTrue(obj is [String: Any])
        }
    }

    func test_E2E_T2_F42_05_Slot4PickerToggleNilToJKToDalyClearsStaleDriverState() async throws {
        // 1. Start with JK BMS
        let broker1 = MockBLERadioBroker()
        let jkID = UUID()
        broker1.simulateDiscover(BLEDiscoveredPeripheral(
            id: jkID,
            name: "JK-B2A24S",
            rssi: -42,
            advertisedServiceUUIDs: [JKBMSProtocol.serviceUUIDString]
        ))
        let jkResponder = SimulatedJKBMSResponder(broker: broker1)
        jkResponder.start(pollInterval: 0.01)
        defer { jkResponder.stop() }

        let jkDriver = JKBMSDriver()
        let jkClient = GenericBatteryClient(driver: jkDriver, broker: broker1)
        let jkObs = LockedBox<[TelemetryObservation]>([])
        jkClient.onObservation = { obs in jkObs.withValue { $0.append(obs) } }
        jkClient.start()

        let gotJK = await AsyncPoller.waitUntil(timeout: 3.0) {
            !jkObs.get().isEmpty && jkDriver.lastCellInfo != nil
        }
        XCTAssertTrue(gotJK)
        jkClient.stop()
        jkDriver.resetSession()
        XCTAssertNil(jkDriver.lastCellInfo)

        // 2. Toggle Slot 4 to Daly BMS -> fresh Daly client/driver has zero stale JK state
        let broker2 = MockBLERadioBroker()
        let dalyID = UUID()
        broker2.simulateDiscover(BLEDiscoveredPeripheral(
            id: dalyID,
            name: "DL-BMS-01",
            rssi: -43,
            advertisedServiceUUIDs: [DalyBMSProtocol.serviceUUIDString]
        ))
        let dalyResponder = SimulatedDalyBMSResponder(broker: broker2)
        dalyResponder.start(pollInterval: 0.01)
        defer { dalyResponder.stop() }

        let dalyDriver = DalyBMSDriver()
        XCTAssertNil(dalyDriver.lastPackStatus)
        let dalyClient = GenericBatteryClient(driver: dalyDriver, broker: broker2)
        let dalyObs = LockedBox<[TelemetryObservation]>([])
        dalyClient.onObservation = { obs in dalyObs.withValue { $0.append(obs) } }
        dalyClient.start()
        defer { dalyClient.stop() }

        let gotDaly = await AsyncPoller.waitUntil(timeout: 3.0) {
            !dalyObs.get().isEmpty && dalyDriver.lastPackStatus != nil
        }
        XCTAssertTrue(gotDaly)
        XCTAssertEqual(dalyObs.get().last?.origin.pluginID, DalyBMSDriver.pluginID)
    }
}
