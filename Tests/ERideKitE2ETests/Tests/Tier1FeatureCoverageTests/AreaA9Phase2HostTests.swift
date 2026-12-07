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

final class AreaA9Phase2HostTests: XCTestCase {

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("eride-e2e-a9-t1-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeLoopbackZeehoPlugin(
        probePort: UInt16 = 0,
        screenProfileID: String = ZeehoDisplayConfig.defaultScreenProfileID,
        targetFPS: Int = 30,
        preferJPEG: Bool = true,
        secretStore: (any SecretStoreProtocol)? = nil,
        logger: (any RideLoggerProtocol)? = nil
    ) -> ZeehoDisplayPlugin {
        let cfg = ZeehoDisplayConfig(
            probePort: probePort,
            streamPort: 0,
            auxControlPort: 0,
            auxStatusPort: 0,
            targetIPOverride: "127.0.0.1",
            screenProfileID: screenProfileID,
            targetFPS: targetFPS,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            preferJPEG: preferJPEG
        )
        return ZeehoDisplayPlugin(
            config: cfg,
            profileID: UUID(),
            secretStore: secretStore ?? E2EFaultSecretStore(),
            logger: logger ?? AppLogger(maxCount: 100)
        )
    }

    private func startZeehoOnLoopback(
        _ display: ZeehoDisplayPlugin,
        targetFPS: Int = 30,
        screenProfile: DashScreenProfile = ZeehoScreenProfiles.ae6_1024x484
    ) async throws -> UInt16 {
        let startCfg = DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: screenProfile,
            targetFPS: targetFPS,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: display.currentConfig.encodedData()
        )
        display.start(config: startCfg)
        let bound = await AsyncPoller.waitUntil(timeout: 3.0) {
            display.listeningPorts != nil && display.currentStats.isRunning
        }
        XCTAssertTrue(bound, "Expected ZeehoDisplayPlugin to bind loopback ports")
        return try XCTUnwrap(display.listeningPorts?.stream)
    }

    private func makeLoopbackOpenCastPlugin(
        port: UInt16 = 0,
        screenProfileID: String = OpenCastDisplayConfig.defaultScreenProfileID,
        targetFPS: Int = 15
    ) -> OpenCastDisplayPlugin {
        let cfg = OpenCastDisplayConfig(
            port: port,
            screenProfileID: screenProfileID,
            targetFPS: targetFPS,
            jpegQuality: 0.78,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            targetIPOverride: "127.0.0.1"
        )
        return OpenCastDisplayPlugin(config: cfg)
    }

    // MARK: - F39: AppContainer .pullDriven Display Wiring

    func test_E2E_T1_F39_01_DisplayOutputPortPullDrivenContractWiring() async throws {
        let display = makeLoopbackZeehoPlugin(preferJPEG: true)
        XCTAssertEqual(display.deliveryMode, .pullDriven)

        let renderer = DashboardRenderer()
        let activeProfileBox = LockedBox<DashScreenProfile>(display.currentScreenProfile)
        let statsEvents = LockedBox<[DisplayStats]>([])
        let profileEvents = LockedBox<[DashScreenProfile]>([])
        let demandEvents = LockedBox<[Bool]>([])
        let pullCount = LockedBox<Int>(0)
        let logEvents = LockedBox<[String]>([])

        display.onStatsChanged = { stats in
            statsEvents.withValue { $0.append(stats) }
        }
        display.onScreenProfileChanged = { profile in
            activeProfileBox.set(profile)
            profileEvents.withValue { $0.append(profile) }
        }
        display.onDemandChanged = { demanded in
            demandEvents.withValue { $0.append(demanded) }
        }
        display.onPullFrameRequested = {
            pullCount.withValue { $0 += 1 }
            let snapshot = UnifiedRideSnapshot(speedKmh: 36.5, powerWatts: 820, batteryPercent: 88, batteryVoltageVolts: 72.4)
            let signals = RenderSignals(snapshot: snapshot, nowUptime: ProcessInfo.processInfo.systemUptime)
            return renderer.renderFrame(
                themeID: "cockpit",
                signals: signals,
                screenProfile: activeProfileBox.get()
            )
        }
        display.onLog = { msg in
            logEvents.withValue { $0.append(msg) }
        }

        let streamPort = try await startZeehoOnLoopback(display)
        defer { display.stop() }

        let peer = try await ZeehoReverseTCPPeer.connect(port: streamPort, timeout: 4.0)
        defer { peer.close() }

        let huid = try await peer.performAuthHandshake(timeout: 4.0)
        XCTAssertFalse(huid.isEmpty)

        let cap = ZeehoCapabilityPayload(width: 848, height: 480, maxFPS: 30, codecMask: 0x03, topInset: 0, keepoutFlags: 0)
        _ = try await peer.sendCapability(cap, timeout: 4.0)
        let pulled = try await peer.pullFrame(frameSeq: 1, flags: 0x03, timeout: 4.0)

        XCTAssertEqual(pulled.frameSeq, 1)
        XCTAssertFalse(pulled.mediaBytes.isEmpty)
        XCTAssertGreaterThanOrEqual(pullCount.get(), 1)
        XCTAssertTrue(demandEvents.get().contains(true))
        XCTAssertTrue(profileEvents.get().contains(where: { $0.width == 848 && $0.height == 480 }))
        XCTAssertFalse(statsEvents.get().isEmpty)
        XCTAssertFalse(logEvents.get().isEmpty)
    }

    func test_E2E_T1_F39_02_PullDrivenRenderPathTriggersSyncWithoutDeadlock() async throws {
        let display = makeLoopbackZeehoPlugin(preferJPEG: true)
        let renderer = DashboardRenderer()

        struct RenderState: Sendable {
            var themeID: String = "cockpit"
            var snapshot = UnifiedRideSnapshot(speedKmh: 12.0, powerWatts: 220.0, batteryPercent: 80.0, batteryVoltageVolts: 68.0)
            var screenProfile: DashScreenProfile = ZeehoScreenProfiles.standard848x480
            var activeDisplayID: ObjectIdentifier?
        }
        let stateBox = LockedBox<RenderState>(RenderState(activeDisplayID: ObjectIdentifier(display)))

        display.onScreenProfileChanged = { newProfile in
            stateBox.withValue { $0.screenProfile = newProfile }
        }
        display.onPullFrameRequested = { [weak display] in
            guard let display else { return nil }
            let st = stateBox.get()
            guard st.activeDisplayID == ObjectIdentifier(display) else { return nil }
            let signals = RenderSignals(snapshot: st.snapshot, nowUptime: ProcessInfo.processInfo.systemUptime)
            return renderer.renderFrame(themeID: st.themeID, signals: signals, screenProfile: st.screenProfile)
        }

        let streamPort = try await startZeehoOnLoopback(display)
        defer { display.stop() }

        let peer = try await ZeehoReverseTCPPeer.connect(port: streamPort, timeout: 4.0)
        defer { peer.close() }
        _ = try await peer.performAuthHandshake(timeout: 4.0)
        _ = try await peer.sendCapability(ZeehoCapabilityPayload(width: 848, height: 480, maxFPS: 30, codecMask: 0x03), timeout: 4.0)

        let updater = Task {
            for tick in 1...40 {
                stateBox.withValue { st in
                    st.snapshot.speedKmh = Double(tick)
                    st.snapshot.powerWatts = Double(tick * 25)
                }
                try? await Task.sleep(nanoseconds: 5_000_000)
            }
        }
        defer { updater.cancel() }

        for seq: UInt32 in 1...8 {
            let resp = try await peer.pullFrame(frameSeq: seq, flags: 0x03, timeout: 4.0)
            XCTAssertEqual(resp.frameSeq, seq)
            XCTAssertFalse(resp.mediaBytes.isEmpty)
        }
    }

    func test_E2E_T1_F39_03_OnDemandChangedTogglesHighFreqRenderReadiness() async throws {
        let display = makeLoopbackZeehoPlugin(preferJPEG: true)
        let renderer = DashboardRenderer()
        let demandHistory = LockedBox<[Bool]>([])

        display.onDemandChanged = { demanded in
            demandHistory.withValue { $0.append(demanded) }
        }
        display.onPullFrameRequested = {
            let signals = RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 28.0), nowUptime: ProcessInfo.processInfo.systemUptime)
            return renderer.renderFrame(themeID: "minimal", signals: signals, screenProfile: display.currentScreenProfile)
        }

        let streamPort = try await startZeehoOnLoopback(display)
        XCTAssertFalse(display.acceptsVideoFrames)

        var gate = DashboardFrameGate()
        XCTAssertTrue(gate.shouldRenderFrame(at: 1.0, targetFPS: 30, idleGateEnabled: true, speedKmh: 0, powerWatts: 0, themeHasAmbientAnimation: false))
        XCTAssertFalse(gate.shouldRenderFrame(at: 1.1, targetFPS: 30, idleGateEnabled: true, speedKmh: 0, powerWatts: 0, themeHasAmbientAnimation: false))

        let peer = try await ZeehoReverseTCPPeer.connect(port: streamPort, timeout: 4.0)
        _ = try await peer.performAuthHandshake(timeout: 4.0)
        _ = try await peer.pullFrame(frameSeq: 1, flags: 0x03, timeout: 4.0)

        let demandedTrue = await AsyncPoller.waitUntil(timeout: 4.0) {
            display.acceptsVideoFrames && demandHistory.get().contains(true)
        }
        XCTAssertTrue(demandedTrue)

        gate.wakeImmediately(at: 1.1)
        XCTAssertTrue(gate.shouldRenderFrame(at: 1.1, targetFPS: 30, idleGateEnabled: true, speedKmh: 0, powerWatts: 0, themeHasAmbientAnimation: false))

        peer.close()
        display.stop()

        let demandedFalse = await AsyncPoller.waitUntil(timeout: 4.0) {
            !display.acceptsVideoFrames && demandHistory.get().last == false
        }
        XCTAssertTrue(demandedFalse)
    }

    func test_E2E_T1_F39_04_PushDrivenRegressionPreservedAlongsidePullPath() async throws {
        let openCast = makeLoopbackOpenCastPlugin(port: 0, targetFPS: 15)
        let zeeho = makeLoopbackZeehoPlugin(preferJPEG: true)
        let ninebot = NinebotDisplayPlugin()

        if case .pushDriven(let fps) = openCast.deliveryMode {
            XCTAssertEqual(fps, 15)
        } else {
            XCTFail("Expected OpenCastDisplayPlugin to be .pushDriven")
        }
        if case .pushDriven = ninebot.deliveryMode {
        } else {
            XCTFail("Expected NinebotDisplayPlugin to be .pushDriven")
        }
        XCTAssertEqual(zeeho.deliveryMode, .pullDriven)

        let renderer = DashboardRenderer()
        zeeho.onPullFrameRequested = {
            let sig = RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 40), nowUptime: ProcessInfo.processInfo.systemUptime)
            return renderer.renderFrame(themeID: "cockpit", signals: sig, screenProfile: zeeho.currentScreenProfile)
        }

        openCast.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.standard848x480,
            targetFPS: 15,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: openCast.currentConfig.encodedData()
        ))
        defer { openCast.stop() }

        let openCastStarted = await AsyncPoller.waitUntil(timeout: 3.0) {
            openCast.listeningPort != nil && openCast.currentStats.isRunning && openCast.acceptsVideoFrames
        }
        XCTAssertTrue(openCastStarted)
        let castPort = try XCTUnwrap(openCast.listeningPort)

        let zeehoPort = try await startZeehoOnLoopback(zeeho)
        defer { zeeho.stop() }

        let frame = try XCTUnwrap(renderer.renderFrame(
            themeID: "cockpit",
            signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 42), nowUptime: 10.0),
            screenProfile: OpenCastScreenProfiles.standard848x480
        ))
        openCast.submitFrame(frame)

        let gotJPEG = await AsyncPoller.waitUntilAsync(timeout: 3.0) {
            guard let resp = try? await HTTPClientHelper.get(port: castPort, path: "/frame.jpg") else { return false }
            return resp.statusCode == 200 && resp.body.count > 100
        }
        XCTAssertTrue(gotJPEG)

        let peer = try await ZeehoReverseTCPPeer.connect(port: zeehoPort, timeout: 4.0)
        defer { peer.close() }
        _ = try await peer.performAuthHandshake(timeout: 4.0)
        let pulled = try await peer.pullFrame(frameSeq: 1, flags: 0x03, timeout: 4.0)
        XCTAssertFalse(pulled.mediaBytes.isEmpty)
    }

    func test_E2E_T1_F39_05_PullDrivenScreenProfileRescalePropagation() async throws {
        let display = makeLoopbackZeehoPlugin(preferJPEG: true)
        let renderer = DashboardRenderer()
        let activeProfile = LockedBox<DashScreenProfile>(display.currentScreenProfile)
        let profileHistory = LockedBox<[DashScreenProfile]>([])

        display.onScreenProfileChanged = { prof in
            activeProfile.set(prof)
            profileHistory.withValue { $0.append(prof) }
        }
        display.onPullFrameRequested = {
            let prof = activeProfile.get()
            let sig = RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 55.0), nowUptime: ProcessInfo.processInfo.systemUptime)
            return renderer.renderFrame(themeID: "telemetry_pro", signals: sig, screenProfile: prof)
        }

        let streamPort = try await startZeehoOnLoopback(display)
        defer { display.stop() }

        let peer = try await ZeehoReverseTCPPeer.connect(port: streamPort, timeout: 4.0)
        defer { peer.close() }
        _ = try await peer.performAuthHandshake(timeout: 4.0)

        let cap1 = ZeehoCapabilityPayload(width: 848, height: 480, maxFPS: 30, codecMask: 0x03, topInset: 0, keepoutFlags: 0)
        _ = try await peer.sendCapability(cap1, timeout: 4.0)
        let resized1 = await AsyncPoller.waitUntil(timeout: 4.0) {
            display.currentScreenProfile.width == 848 && display.currentScreenProfile.height == 480
        }
        XCTAssertTrue(resized1)
        let pull1 = try await peer.pullFrame(frameSeq: 1, flags: 0x03, timeout: 4.0)
        XCTAssertFalse(pull1.mediaBytes.isEmpty)

        let cap2 = ZeehoCapabilityPayload(width: 1024, height: 600, maxFPS: 60, codecMask: 0x03, topInset: 44, keepoutFlags: 1)
        _ = try await peer.sendCapability(cap2, timeout: 4.0)
        let resized2 = await AsyncPoller.waitUntil(timeout: 4.0) {
            display.currentScreenProfile.width == 1024 && display.currentScreenProfile.height == 600
        }
        XCTAssertTrue(resized2)
        let pull2 = try await peer.pullFrame(frameSeq: 2, flags: 0x03, timeout: 4.0)
        XCTAssertFalse(pull2.mediaBytes.isEmpty)
        XCTAssertEqual(display.currentScreenProfile.insets.top, 44)
    }

    // MARK: - F40: Display Lifecycle Generalization

    func test_E2E_T1_F40_01_GenericDisplayConfigDecodingAcrossAllThreeDisplays() throws {
        let nbCfg = NinebotDisplayConfig(model: .sevenInch, targetIPOverride: "192.168.1.99", targetFPS: 25, idleFrameGateEnabled: false, allowReusePort: true)
        let zeehoCfg = ZeehoDisplayConfig(probePort: 10930, streamPort: 10922, targetIPOverride: "192.168.1.55", screenProfileID: ZeehoScreenProfiles.wide1024x600.id, targetFPS: 30, preferredBitrateBps: 3_000_000, idleFrameGateEnabled: false, allowReusePort: true)
        let castCfg = OpenCastDisplayConfig(port: 8848, screenProfileID: OpenCastScreenProfiles.ultraWide1024x480.id, targetFPS: 20, jpegQuality: 0.85, idleFrameGateEnabled: false, allowReusePort: true, targetIPOverride: "192.168.1.77")

        let nbProfile = VehicleProfile.template(name: "NB", displayPluginID: NinebotDisplayPlugin.pluginID, pluginConfigs: [NinebotDisplayPlugin.pluginID: try XCTUnwrap(nbCfg.encodedData())])
        let zeehoProfile = VehicleProfile.template(name: "ZH", displayPluginID: ZeehoDisplayPlugin.pluginID, pluginConfigs: [ZeehoDisplayPlugin.pluginID: try XCTUnwrap(zeehoCfg.encodedData())])
        let castProfile = VehicleProfile.template(name: "OC", displayPluginID: OpenCastDisplayPlugin.pluginID, pluginConfigs: [OpenCastDisplayPlugin.pluginID: try XCTUnwrap(castCfg.encodedData())])

        let decodedNB = NinebotDisplayConfig.decode(from: nbProfile)
        let decodedZH = ZeehoDisplayConfig.decode(from: zeehoProfile)
        let decodedOC = OpenCastDisplayConfig.decode(from: castProfile)

        XCTAssertEqual(decodedNB.model, .sevenInch)
        XCTAssertEqual(decodedNB.targetIPOverride, "192.168.1.99")
        XCTAssertEqual(decodedZH.resolvedScreenProfile.width, 1024)
        XCTAssertEqual(decodedZH.resolvedScreenProfile.height, 600)
        XCTAssertEqual(decodedZH.preferredBitrateBps, 3_000_000)
        XCTAssertEqual(decodedOC.port, 8848)
        XCTAssertEqual(decodedOC.resolvedScreenProfile.width, 1024)
        XCTAssertEqual(decodedOC.resolvedScreenProfile.height, 480)
        XCTAssertEqual(decodedOC.jpegQuality, 0.85, accuracy: 0.001)
    }

    func test_E2E_T1_F40_02_ActivateAndReloadProfileForPhase2Displays() async throws {
        // 1. OpenCast activation -> reload with new screen profile
        let castCfg1 = OpenCastDisplayConfig(port: 0, screenProfileID: OpenCastScreenProfiles.standard848x480.id, targetFPS: 15, idleFrameGateEnabled: false, allowReusePort: true)
        let cast = OpenCastDisplayPlugin(config: castCfg1)
        cast.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: castCfg1.resolvedScreenProfile,
            targetFPS: 15,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: castCfg1.encodedData()
        ))
        let castUp = await AsyncPoller.waitUntil(timeout: 3.0) { cast.currentStats.isRunning }
        XCTAssertTrue(castUp)
        XCTAssertEqual(cast.currentScreenProfile.width, 848)

        let castCfg2 = OpenCastDisplayConfig(port: 0, screenProfileID: OpenCastScreenProfiles.wide1024x600.id, targetFPS: 24, idleFrameGateEnabled: false, allowReusePort: true)
        cast.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: castCfg2.resolvedScreenProfile,
            targetFPS: 24,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: castCfg2.encodedData()
        ))
        let castReloaded = await AsyncPoller.waitUntil(timeout: 3.0) {
            cast.currentStats.isRunning && cast.currentScreenProfile.width == 1024 && cast.currentScreenProfile.height == 600
        }
        XCTAssertTrue(castReloaded)
        cast.stop()

        // 2. Zeeho activation -> reload with new screen profile
        let zeeho = makeLoopbackZeehoPlugin(screenProfileID: ZeehoScreenProfiles.compact480x272.id)
        _ = try await startZeehoOnLoopback(zeeho, screenProfile: ZeehoScreenProfiles.compact480x272)
        XCTAssertEqual(zeeho.currentScreenProfile.width, 480)

        let zeehoCfg2 = ZeehoDisplayConfig(probePort: 0, streamPort: 0, auxControlPort: 0, auxStatusPort: 0, targetIPOverride: "127.0.0.1", screenProfileID: ZeehoScreenProfiles.wide1024x600.id, targetFPS: 30, idleFrameGateEnabled: false, allowReusePort: true)
        zeeho.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: zeehoCfg2.resolvedScreenProfile,
            targetFPS: 30,
            idleFrameGateEnabled: false,
            allowReusePort: true,
            pluginConfigData: zeehoCfg2.encodedData()
        ))
        let zeehoReloaded = await AsyncPoller.waitUntil(timeout: 3.0) {
            zeeho.currentStats.isRunning && zeeho.currentScreenProfile.width == 1024 && zeeho.currentScreenProfile.height == 600
        }
        XCTAssertTrue(zeehoReloaded)
        zeeho.stop()
    }

    func test_E2E_T1_F40_03_GeneralizedDisplayReachabilityProbeDispatch() async throws {
        let udpResponder = try ZeehoUDPProbeResponder(port: 0, behavior: .validAck(hwCaps: 0x0003))
        defer { udpResponder.stop() }

        let zeeho = makeLoopbackZeehoPlugin(probePort: udpResponder.actualPort)
        let openCast = makeLoopbackOpenCastPlugin()
        let ninebot = NinebotDisplayPlugin()

        let ports: [any DisplayOutputPort] = [ninebot, zeeho, openCast]
        XCTAssertEqual(ports.count, 3)

        let zeehoReachable = await zeeho.probeReachability(
            context: LocalNetworkContext(wifiIP: "127.0.0.1", allIPv4Addresses: ["127.0.0.1"]),
            config: nil
        )
        XCTAssertTrue(zeehoReachable)
        XCTAssertEqual(udpResponder.receivedRequests.count, 1)

        let lanCtx = LocalNetworkContext(wifiIP: "192.168.1.44", allIPv4Addresses: ["192.168.1.44"])
        let openCastReachable = await openCast.probeReachability(context: lanCtx, config: nil)
        XCTAssertTrue(openCastReachable)
        XCTAssertTrue(ninebot.matchesNetworkContext(lanCtx))
    }

    func test_E2E_T1_F40_04_GeneralizedStartStreamingLifecycle() async throws {
        let renderer = DashboardRenderer()
        let openCast = makeLoopbackOpenCastPlugin()
        let zeeho = makeLoopbackZeehoPlugin()
        zeeho.onPullFrameRequested = {
            renderer.renderFrame(themeID: "cockpit", signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 20), nowUptime: 1.0), screenProfile: zeeho.currentScreenProfile)
        }

        let displays: [any DisplayOutputPort] = [openCast, zeeho]
        for port in displays {
            let statsSeen = LockedBox<Bool>(false)
            port.onStatsChanged = { stats in
                if stats.isRunning { statsSeen.set(true) }
            }
            let startCfg = DisplayStartConfig(
                localIP: "127.0.0.1",
                targetIP: "127.0.0.1",
                screenProfile: port.currentScreenProfile,
                targetFPS: 20,
                idleFrameGateEnabled: false,
                allowReusePort: true,
                pluginConfigData: nil
            )
            port.start(config: startCfg)
            let started = await AsyncPoller.waitUntil(timeout: 3.0) {
                port.currentStats.isRunning && statsSeen.get()
            }
            XCTAssertTrue(started, "Expected \(port.pluginID) to start cleanly via DisplayOutputPort")
            port.updateRuntime(targetFPS: 25, idleFrameGateEnabled: true)
            if let frame = renderer.renderFrame(themeID: "cockpit", signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 25), nowUptime: 2.0), screenProfile: port.currentScreenProfile) {
                port.submitFrame(frame)
            }
            port.stop()
            XCTAssertFalse(port.currentStats.isRunning)
        }
    }

    func test_E2E_T1_F40_05_GarageViewModelActiveDisplayModelNameGeneric() {
        let displays: [any DisplayOutputPort] = [
            NinebotDisplayPlugin(),
            ZeehoDisplayPlugin(),
            OpenCastDisplayPlugin()
        ]
        let descriptors = [
            NinebotDisplayPlugin.settingsDescriptor,
            ZeehoDisplayPlugin.settingsDescriptor,
            OpenCastDisplayPlugin.settingsDescriptor
        ]

        XCTAssertEqual(Set(displays.map(\.pluginID)).count, 3)
        for (port, desc) in zip(displays, descriptors) {
            XCTAssertEqual(port.pluginID, desc.pluginID)
            XCTAssertEqual(desc.slotKind, .displayOutput)
            XCTAssertFalse(port.displayName.isEmpty)
            XCTAssertFalse(port.currentScreenProfile.displayName.isEmpty)
            XCTAssertGreaterThan(port.currentScreenProfile.width, 0)
            XCTAssertGreaterThan(port.currentScreenProfile.height, 0)
        }
    }

    // MARK: - F41: Slot 1/3/4 Generalization, AutoParamSync & GenericBatteryClient Invariants

    func test_E2E_T1_F41_01_GeneralizedCredentialSummaryForNonNinebotSlot1() throws {
        let store = E2EFaultSecretStore()
        let m365Profile = VehicleProfile.template(name: "M365", vehiclePluginID: M365VehicleHeadPlugin.pluginID)
        let openCANProfile = VehicleProfile.template(name: "OpenCAN", vehiclePluginID: OpenCANVehicleHeadPlugin.pluginID)

        // Non-Ninebot Slot 1 plugins do not require Ninebot 0x5C credentials
        XCTAssertEqual(NinebotCredentialStorage.load(profileID: m365Profile.id, secretStore: store), .notConfigured)
        XCTAssertEqual(NinebotCredentialStorage.load(profileID: openCANProfile.id, secretStore: store), .notConfigured)

        // Zeeho Display credentials stay isolated in SecretStoreProtocol under its pluginID
        let zhID = try ZeehoPXCIdentityManager(profileID: m365Profile.id, secretStore: store).loadOrCreateIdentity()
        XCTAssertFalse(zhID.huid.isEmpty)
        XCTAssertEqual(NinebotCredentialStorage.load(profileID: m365Profile.id, secretStore: store), .notConfigured)
    }

    func test_E2E_T1_F41_02_SlotPeripheralBindingsRoundTripSlot1And3And4() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let headUUID = UUID()
        let ctrlUUID = UUID()
        let bmsUUID = UUID()

        let bindingsPayload: [String: String] = [
            "vehicleHeadPeripheralID": headUUID.uuidString,
            "vehicleHeadPeripheralName": "MIScooter9911",
            "controllerPeripheralID": ctrlUUID.uuidString,
            "controllerPeripheralName": "FD_72680",
            "batteryBMSPeripheralID": bmsUUID.uuidString,
            "batteryBMSPeripheralName": "JK-B2A24S"
        ]
        let bindingsData = try JSONEncoder().encode(bindingsPayload)
        let m365Data = try XCTUnwrap(M365VehicleConfig(boundPeripheralID: headUUID, boundPeripheralName: "MIScooter9911").encodedData())
        let fdData = try XCTUnwrap(FarDriverVehicleConfig(boundPeripheralName: "FD_72680").encodedData())
        let jkData = try XCTUnwrap(JKBMSConfig(boundPeripheralName: "JK-B2A24S").encodedData())

        let profile = VehicleProfile.template(
            name: "Multi-Slot Bound",
            vehiclePluginID: M365VehicleHeadPlugin.pluginID,
            displayPluginID: OpenCastDisplayPlugin.pluginID,
            controllerPluginID: FarDriverControllerDriver.pluginID,
            batteryPluginID: JKBMSDriver.pluginID,
            pluginConfigs: [
                "app.slot_bindings": bindingsData,
                M365VehicleHeadPlugin.pluginID: m365Data,
                FarDriverControllerDriver.pluginID: fdData,
                JKBMSDriver.pluginID: jkData
            ]
        )

        let store1 = ProfileStore(baseDirectory: dir)
        store1.add(profile)

        let store2 = ProfileStore(baseDirectory: dir)
        let reloaded = try XCTUnwrap(store2.profile(for: profile.id))
        let decodedBindings = try JSONDecoder().decode([String: String].self, from: XCTUnwrap(reloaded.pluginConfigs["app.slot_bindings"]))
        XCTAssertEqual(decodedBindings["vehicleHeadPeripheralID"], headUUID.uuidString)
        XCTAssertEqual(decodedBindings["controllerPeripheralID"], ctrlUUID.uuidString)
        XCTAssertEqual(decodedBindings["batteryBMSPeripheralID"], bmsUUID.uuidString)
        XCTAssertEqual(M365VehicleConfig.decode(from: reloaded).boundPeripheralID, headUUID)
        XCTAssertEqual(FarDriverVehicleConfig.decode(from: reloaded).boundPeripheralName, "FD_72680")
        XCTAssertEqual(JKBMSConfig.decode(from: reloaded).boundPeripheralName, "JK-B2A24S")
    }

    func test_E2E_T1_F41_03_GeneralizedSlotScanAndMatchConfidencePartitioning() {
        let m365Periph = BLEDiscoveredPeripheral(id: UUID(), name: "MIScooter4200", rssi: -45, advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID])
        let openCANPeriph = BLEDiscoveredPeripheral(id: UUID(), name: "ESP32-CAN", rssi: -48, advertisedServiceUUIDs: [OpenCANVehicleHeadPlugin.defaultServiceUUID])
        let fdPeriph = BLEDiscoveredPeripheral(id: UUID(), name: "FD_72680", rssi: -50, advertisedServiceUUIDs: [FarDriverProtocol.serviceUUIDString])
        let jkPeriph = BLEDiscoveredPeripheral(id: UUID(), name: "JK-B2A24S", rssi: -52, advertisedServiceUUIDs: [JKBMSProtocol.serviceUUIDString])
        let antPeriph = BLEDiscoveredPeripheral(id: UUID(), name: "ANT-BMS-24S", rssi: -54, advertisedServiceUUIDs: [ANTBMSProtocol.serviceUUIDString])
        let dalyPeriph = BLEDiscoveredPeripheral(id: UUID(), name: "DL-40D6FD3223A2", rssi: -55, advertisedServiceUUIDs: [DalyBMSProtocol.serviceUUIDString])

        let m365 = M365VehicleHeadPlugin()
        let openCAN = OpenCANVehicleHeadPlugin()
        let fd = FarDriverControllerDriver()
        let jk = JKBMSDriver()
        let ant = ANTBMSDriver()
        let daly = DalyBMSDriver()

        XCTAssertEqual(m365.matchConfidence(for: m365Periph), 90)
        XCTAssertEqual(m365.matchConfidence(for: openCANPeriph), 0)
        XCTAssertEqual(openCAN.matchConfidence(for: openCANPeriph), 95)
        XCTAssertEqual(openCAN.matchConfidence(for: fdPeriph), 0)

        XCTAssertEqual(fd.matchConfidence(for: fdPeriph, boundPeripheralID: nil), 90)
        XCTAssertEqual(fd.matchConfidence(for: jkPeriph, boundPeripheralID: nil), 0)
        XCTAssertEqual(fd.matchConfidence(for: antPeriph, boundPeripheralID: nil), 0)

        XCTAssertEqual(jk.matchConfidence(for: jkPeriph, boundPeripheralID: nil), 90)
        XCTAssertEqual(jk.matchConfidence(for: fdPeriph, boundPeripheralID: nil), 0)
        XCTAssertEqual(ant.matchConfidence(for: antPeriph, boundPeripheralID: nil), 90)
        XCTAssertEqual(ant.matchConfidence(for: jkPeriph, boundPeripheralID: nil), 0)
        XCTAssertEqual(daly.matchConfidence(for: dalyPeriph, boundPeripheralID: nil), 90)
        XCTAssertEqual(daly.matchConfidence(for: fdPeriph, boundPeripheralID: nil), 0)
    }

    func test_E2E_T1_F41_04_AutoParamSyncCapabilityRemainsLoggingOnly() throws {
        let fixture = try FixtureLoader.loadFarDriverFrames()
        let driver = FarDriverControllerDriver()
        let router = CapabilityRouter()
        let logger = AppLogger(maxCount: 100)

        let profile = VehicleProfile.template(
            name: "FarDriver Logging Only",
            controllerPluginID: FarDriverControllerDriver.pluginID,
            calibration: CalibrationSpec(circumferenceMeters: 1.1234)
        )

        let discoveredBox = LockedBox<[AutoSyncedVehicleParams]>([])
        router.onAutoParamsDiscovered = { params in
            discoveredBox.withValue { $0.append(params) }
            logger.log("AutoParamSync discovered: \(params.pluginID) polePairs=\(params.polePairs ?? -1)", category: "SYNC")
        }
        router.register(plugins: [driver])

        for hex in [fixture.autoParamFrames.addr12PolePairsHex, fixture.autoParamFrames.addrA0ModelPrefixHex, fixture.autoParamFrames.addrD0GeometryHex] {
            let data = try FixtureLoader.decodeHex(hex)
            let obs = driver.ingestNotification(data: data, characteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString, timestamp: Date(), uptime: 10.0)
            XCTAssertTrue(obs.isEmpty, "Config parameter buckets should not emit telemetry observations")
        }

        let captured = discoveredBox.get()
        XCTAssertGreaterThanOrEqual(captured.count, 3)
        XCTAssertEqual(captured.first?.polePairs, fixture.autoParamFrames.expectedPolePairs)
        XCTAssertEqual(profile.calibration.circumferenceMeters, 1.1234, accuracy: 0.0001)
        XCTAssertTrue(logger.exportText().contains("AutoParamSync discovered"))
    }

    func test_E2E_T1_F41_05_GenericBatteryClientFirstWriteCharAndIneligiblePower() async throws {
        let broker = MockBLERadioBroker()
        let bmsID = UUID()
        let preset: ANTBMSCharacteristicPreset = .ffe1NotifyFfe2Write

        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: bmsID,
            name: "ANT-BMS-24S",
            rssi: -44,
            advertisedServiceUUIDs: [ANTBMSProtocol.serviceUUIDString]
        ))
        // Put FFE1 first in characteristic list while driver specifies writeCharacteristicUUIDs = [FFE2]
        broker.setSimulatedCharacteristics(
            [ANTBMSProtocol.serviceUUIDString: [ANTBMSProtocol.ffe1UUIDString, ANTBMSProtocol.ffe2UUIDString]],
            supportsBothWriteModes: true,
            for: bmsID
        )

        let responder = SimulatedANTBMSResponder(broker: broker, preset: preset)
        responder.start(pollInterval: 0.01)
        defer { responder.stop() }

        let antCfg = ANTBMSConfig(protocolVariant: .new7EA1, characteristicPreset: preset, pollIntervalMs: 250)
        let driver = ANTBMSDriver(config: antCfg)
        XCTAssertEqual(driver.linkProfile.writeCharacteristicUUIDs.first, ANTBMSProtocol.ffe2UUIDString)

        let client = GenericBatteryClient(driver: driver, broker: broker)
        let received = LockedBox<[TelemetryObservation]>([])
        client.onObservation = { obs in
            received.withValue { $0.append(obs) }
        }
        client.start()
        defer { client.stop() }

        let gotObs = await AsyncPoller.waitUntil(timeout: 3.0) {
            !received.get().isEmpty && !responder.recordedRequests.isEmpty
        }
        XCTAssertTrue(gotObs)
        XCTAssertTrue(responder.writeCharacteristicMismatches.isEmpty)
        for obs in received.get() {
            XCTAssertEqual(obs.powerEvidence?.tier, .ineligible)
            XCTAssertEqual(obs.powerEvidence?.state, .unknown)
        }
    }

    // MARK: - F42: Descriptor Ordering, Slot 4 Picker & Generic Config Sheet Contracts

    func test_E2E_T1_F42_01_PluginRegistrySlot1OrderingAndAll11Descriptors() {
        let allDescriptors: [PluginSettingsDescriptor] = [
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

        let slot1 = allDescriptors.filter { $0.slotKind == .vehicleHead }
        XCTAssertEqual(slot1.map(\.pluginID), [
            NinebotTelemetrySession.pluginID,
            M365VehicleHeadPlugin.pluginID,
            OpenCANVehicleHeadPlugin.pluginID
        ])
        XCTAssertEqual(slot1.last?.pluginID, OpenCANVehicleHeadPlugin.pluginID)

        let slot2 = allDescriptors.filter { $0.slotKind == .displayOutput }
        XCTAssertEqual(slot2.count, 3)
        let slot3 = allDescriptors.filter { $0.slotKind == .motorController }
        XCTAssertEqual(slot3.count, 2)
        let slot4 = allDescriptors.filter { $0.slotKind == .batteryAndRange }
        XCTAssertEqual(slot4.count, 3)
    }

    func test_E2E_T1_F42_02_PluginRegistrySlot4PickerAndMakeBatteryDriver() {
        let drivers: [any SmartBMSDriver] = [
            JKBMSDriver(),
            ANTBMSDriver(),
            DalyBMSDriver()
        ]
        let descriptors = [
            JKBMSDriver.settingsDescriptor,
            ANTBMSDriver.settingsDescriptor,
            DalyBMSDriver.settingsDescriptor
        ]

        for (driver, desc) in zip(drivers, descriptors) {
            XCTAssertEqual(driver.pluginID, desc.pluginID)
            XCTAssertEqual(desc.slotKind, .batteryAndRange)
            XCTAssertTrue(desc.supportsBLEScanning)
            XCTAssertFalse(desc.supportsDedicatedSettingsSheet)
            XCTAssertEqual(driver.linkProfile.slotID, .batteryBMS)
        }
    }

    func test_E2E_T1_F42_03_VehicleBuilderSlot4BatteryPickerAndAuthorityRecompute() {
        let profile = VehicleProfile.template(
            name: "BMS + FarDriver Build",
            vehiclePluginID: nil,
            displayPluginID: nil,
            controllerPluginID: FarDriverControllerDriver.pluginID,
            batteryPluginID: JKBMSDriver.pluginID,
            fieldAuthority: FieldAuthorityPolicy(
                speedPriority: [.controller, .phoneSensor],
                powerPriority: [.controller, .batteryBMS],
                batteryPercentPriority: [.batteryBMS, .controller],
                batteryVoltagePriority: [.batteryBMS, .controller]
            )
        )

        let ctrlOrigin = TelemetryOrigin(domain: .controller, pluginID: FarDriverControllerDriver.pluginID, displayLabel: "FarDriver")
        let bmsOrigin = TelemetryOrigin(domain: .batteryBMS, pluginID: JKBMSDriver.pluginID, displayLabel: "JKBMS")

        let ctrlObs = TelemetryObservation(
            origin: ctrlOrigin,
            observedUptime: 10.0,
            speedKmh: 35.0,
            powerWatts: 900.0,
            batteryPercent: 75.0,
            batteryVoltageVolts: 71.0
        )
        let bmsObs = TelemetryObservation(
            origin: bmsOrigin,
            observedUptime: 10.0,
            batteryPercent: 84.0,
            batteryVoltageVolts: 72.2
        )

        let arb = FieldArbiter.arbitrate(profile: profile, observations: [ctrlObs, bmsObs], nowUptime: 10.1)
        var resolver = BatteryResolver()
        let bat = resolver.resolve(
            arbitratedPercent: arb.batteryPercent,
            arbitratedVoltage: arb.batteryVoltageVolts,
            currentAmps: arb.lineCurrentAmps,
            arbitratedRangeKm: arb.estimatedRangeKm,
            packSpec: profile.batteryPack,
            fieldAuthority: profile.fieldAuthority,
            rangePolicy: profile.rangePolicy,
            effectiveWhPerKm: profile.batteryPack.baseWhPerKm
        )

        XCTAssertEqual(arb.ownership[.batteryPercent]?.domain, .batteryBMS)
        XCTAssertEqual(arb.ownership[.batteryVoltage]?.domain, .batteryBMS)
        XCTAssertEqual(bat.percent ?? -1, 84.0, accuracy: 0.1)
        XCTAssertEqual(bat.voltageVolts ?? -1, 72.2, accuracy: 0.1)
        XCTAssertFalse(bat.batteryIsEstimated)
    }

    func test_E2E_T1_F42_04_GarageViewSlot4BMSScanBindAndDynamicSheetRouting() async throws {
        let broker = MockBLERadioBroker()
        let jkID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: jkID,
            name: "JK-B2A24S-Scan",
            rssi: -41,
            advertisedServiceUUIDs: [JKBMSProtocol.serviceUUIDString]
        ))

        let client = GenericBatteryClient(driver: JKBMSDriver(), broker: broker)
        let discoveredBox = LockedBox<[BLEDiscoveredPeripheral]>([])
        client.onDevicesDiscovered = { list in
            discoveredBox.set(list)
        }
        client.startManualScan()
        defer { client.stop() }

        let found = await AsyncPoller.waitUntil(timeout: 4.0) {
            discoveredBox.get().contains(where: { $0.id == jkID })
        }
        XCTAssertTrue(found)

        // Verify dedicated sheet vs generic JSON sheet routing partition
        let dedicated = [
            NinebotTelemetrySession.settingsDescriptor,
            NinebotDisplayPlugin.settingsDescriptor,
            LingboControllerDriver.settingsDescriptor
        ]
        XCTAssertTrue(dedicated.allSatisfy(\.supportsDedicatedSettingsSheet))

        let generic = [
            M365VehicleHeadPlugin.settingsDescriptor,
            OpenCANVehicleHeadPlugin.settingsDescriptor,
            ZeehoDisplayPlugin.settingsDescriptor,
            OpenCastDisplayPlugin.settingsDescriptor,
            FarDriverControllerDriver.settingsDescriptor,
            JKBMSDriver.settingsDescriptor,
            ANTBMSDriver.settingsDescriptor,
            DalyBMSDriver.settingsDescriptor
        ]
        XCTAssertTrue(generic.allSatisfy { !$0.supportsDedicatedSettingsSheet })
    }

    func test_E2E_T1_F42_05_GenericPluginConfigSheetJSONPersistence() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let m365 = M365VehicleConfig(frameVariant: .extended5AA5, pollIntervalMs: 300, autoConnect: false, pollBMS: true)
        let openCAN = OpenCANVehicleConfig(frameProtocol: .gvretBinary, canBaudKbps: 250, bigEndianSignals: true)
        let zeeho = ZeehoDisplayConfig(probePort: 10930, streamPort: 10922, targetFPS: 24, preferredBitrateBps: 2_000_000)
        let openCast = OpenCastDisplayConfig(port: 8850, targetFPS: 20, jpegQuality: 0.80)
        let farDriver = FarDriverVehicleConfig(autoConnect: true, sendStatusKeepalive: true, pollIntervalMs: 400, polePairsOverride: 24)
        let jk = JKBMSConfig(protocolVariant: .jk02_32s, pollIntervalMs: 750)
        let ant = ANTBMSConfig(protocolVariant: .new7EA1, characteristicPreset: .ffe4NotifyFfe2Write, pollIntervalMs: 600)
        let daly = DalyBMSConfig(protocolVariant: .modbusD2, hostAddress: 0x40, pollIntervalMs: 800)

        var profile = VehicleProfile.template(
            name: "All 8 Generic Configs",
            pluginConfigs: [
                M365VehicleHeadPlugin.pluginID: try XCTUnwrap(m365.encodedData()),
                OpenCANVehicleHeadPlugin.pluginID: try XCTUnwrap(openCAN.encodedData()),
                ZeehoDisplayPlugin.pluginID: try XCTUnwrap(zeeho.encodedData()),
                OpenCastDisplayPlugin.pluginID: try XCTUnwrap(openCast.encodedData()),
                FarDriverControllerDriver.pluginID: try XCTUnwrap(farDriver.encodedData()),
                JKBMSDriver.pluginID: try XCTUnwrap(jk.encodedData()),
                ANTBMSDriver.pluginID: try XCTUnwrap(ant.encodedData()),
                DalyBMSDriver.pluginID: try XCTUnwrap(daly.encodedData())
            ]
        )

        // Pretty-print JSON round-trip (as GenericPluginConfigSheetView does)
        for (key, raw) in profile.pluginConfigs {
            let obj = try JSONSerialization.jsonObject(with: raw)
            let pretty = try JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys])
            profile.pluginConfigs[key] = pretty
        }

        let store1 = ProfileStore(baseDirectory: dir)
        store1.add(profile)
        let store2 = ProfileStore(baseDirectory: dir)
        let reloaded = try XCTUnwrap(store2.profile(for: profile.id))

        XCTAssertEqual(M365VehicleConfig.decode(from: reloaded).frameVariant, .extended5AA5)
        XCTAssertEqual(OpenCANVehicleConfig.decode(from: reloaded).canBaudKbps, 250)
        XCTAssertEqual(ZeehoDisplayConfig.decode(from: reloaded).preferredBitrateBps, 2_000_000)
        XCTAssertEqual(OpenCastDisplayConfig.decode(from: reloaded).port, 8850)
        XCTAssertEqual(FarDriverVehicleConfig.decode(from: reloaded).polePairsOverride, 24)
        XCTAssertEqual(JKBMSConfig.decode(from: reloaded).protocolVariant, .jk02_32s)
        XCTAssertEqual(ANTBMSConfig.decode(from: reloaded).characteristicPreset, .ffe4NotifyFfe2Write)
        XCTAssertEqual(DalyBMSConfig.decode(from: reloaded).hostAddress, 0x40)
    }
}
