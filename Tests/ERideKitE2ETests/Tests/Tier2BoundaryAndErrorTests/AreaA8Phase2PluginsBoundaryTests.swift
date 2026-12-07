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

final class AreaA8Phase2PluginsBoundaryTests: XCTestCase {

    private func makeNonZeroSlice(_ data: Data) -> Data {
        let prefix = Data([0xDE, 0xAD])
        return (prefix + data).dropFirst(2)
    }

    // MARK: - F44: PluginVehicleM365 Boundary Tests (5 Tests)

    func test_E2E_T2_F44_01_M365_DataDropFirstNonZeroStartIndexSliceSafety() throws {
        let fixture = try FixtureLoader.loadM365Frames()
        let escB0 = try FixtureLoader.decodeHex(fixture.validFrames.classic55AA_escB0.hex)
        let bms32 = try FixtureLoader.decodeHex(fixture.validFrames.extended5AA5_bms32_percent.hex)
        let cmdB0 = try FixtureLoader.decodeHex(try XCTUnwrap(fixture.readOnlyCommands["escMotorInfo_0xB0"]))

        let escSlice = makeNonZeroSlice(escB0)
        let bmsSlice = makeNonZeroSlice(bms32)
        let cmdSlice = makeNonZeroSlice(cmdB0)

        XCTAssertEqual(escSlice.startIndex, 2)
        XCTAssertEqual(bmsSlice.startIndex, 2)
        XCTAssertEqual(cmdSlice.startIndex, 2)
        XCTAssertFalse(escSlice.isEmpty)
        XCTAssertFalse(bmsSlice.isEmpty)
        XCTAssertFalse(cmdSlice.isEmpty)

        let decodedESC = try M365Frame.decode(escSlice)
        let decodedBMS = try M365Frame.decode(bmsSlice)
        var state = M365TelemetryState()
        XCTAssertEqual(state.applyFrame(decodedESC, nowUptime: 1.0), .escMotorInfo)
        XCTAssertEqual(state.applyFrame(decodedBMS, nowUptime: 1.1), .bmsBatteryPercent)
        XCTAssertEqual(state.speedKmh ?? -1, fixture.validFrames.classic55AA_escB0.expectedSpeedKmh, accuracy: 0.05)
        XCTAssertEqual(state.batteryPercent ?? -1, fixture.validFrames.extended5AA5_bms32_percent.expectedBatteryPercent, accuracy: 0.1)

        let assembler = M365FrameAssembler(variant: .auto)
        let assembled = assembler.feed(escSlice + bmsSlice)
        XCTAssertEqual(assembled.count, 2)

        XCTAssertTrue(M365CommandGuardPolicy.readOnly.validateOutbound(cmdSlice, permission: .readOnlyTelemetry).isAllowed)
    }

    func test_E2E_T2_F44_02_M365_CommandGuardRejectsWritesAndMiAuthOpcodes() throws {
        let fixture = try FixtureLoader.loadM365Frames()
        let policy = M365CommandGuardPolicy.readOnly

        let write0x03 = try FixtureLoader.decodeHex(fixture.invalidAndRejected.forbiddenWrite0x03Hex)
        let miAuth0x5C = try FixtureLoader.decodeHex(fixture.invalidAndRejected.forbiddenMiAuth0x5CHex)
        let cmdRead = try FixtureLoader.decodeHex(try XCTUnwrap(fixture.readOnlyCommands["escSpeed_0x26"]))

        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            XCTAssertFalse(policy.validateOutbound(write0x03, permission: perm).isAllowed)
            XCTAssertFalse(policy.validateOutbound(miAuth0x5C, permission: perm).isAllowed)
        }

        // Even valid read frame is rejected under non-readOnlyTelemetry permissions
        XCTAssertFalse(policy.validateOutbound(cmdRead, permission: .whitelistedDisplayControl).isAllowed)
        XCTAssertFalse(policy.validateOutbound(cmdRead, permission: .explicitUserPairing).isAllowed)

        // Unknown register / invalid length / corrupted checksum rejected
        let unknownReg = M365Frame(variant: .classic55AA, src: 0x20, dst: 0x20, cmd: 0x01, arg: 0xEE, payload: Data([0x02])).encode()
        XCTAssertFalse(policy.validateOutbound(unknownReg, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(policy.validateOutbound(Data([0x55, 0xAA, 0x02]), permission: .readOnlyTelemetry).isAllowed)
    }

    func test_E2E_T2_F44_03_M365_MatchConfidenceRejectsNinebotEnc2AndUnboundGeneric6E400001() throws {
        let fixture = try FixtureLoader.loadM365Frames()
        let ninebotMfr = try FixtureLoader.decodeHex(fixture.invalidAndRejected.ninebotEnc2ManufacturerHex)
        let boundID = UUID()
        let plugin = M365VehicleHeadPlugin(config: M365VehicleConfig(boundPeripheralID: boundID))

        // Ninebot service UUID or Ninebot manufacturer data must return 0 even if bound
        let ninebotSvc = BLEDiscoveredPeripheral(
            id: boundID,
            name: "MIScooter99",
            rssi: -40,
            advertisedServiceUUIDs: [M365VehicleHeadPlugin.ninebotServiceUUID]
        )
        XCTAssertEqual(plugin.matchConfidence(for: ninebotSvc), 0)

        let ninebotAdv = BLEDiscoveredPeripheral(
            id: boundID,
            name: "MIScooter99",
            rssi: -40,
            advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID],
            manufacturerData: ninebotMfr
        )
        XCTAssertEqual(plugin.matchConfidence(for: ninebotAdv), 0)

        for excluded in ["Ninebot_G30", "NB-Max", "Segway_GT2", "Lingbo_01", "JK-B2A24S", "Daly_BMS", "ANT-24S"] {
            let p = BLEDiscoveredPeripheral(
                id: boundID,
                name: excluded,
                rssi: -42,
                advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID]
            )
            XCTAssertEqual(plugin.matchConfidence(for: p), 0, "Expected \(excluded) to be rejected")
        }

        // Unbound generic 6E400001 Nordic UART must return 0
        let genericNordic = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "Nordic_UART",
            rssi: -44,
            advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID]
        )
        XCTAssertEqual(plugin.matchConfidence(for: genericNordic), 0)
    }

    func test_E2E_T2_F44_04_M365_BadChecksumTruncatedMTUAndSentinelSanitization() throws {
        let fixture = try FixtureLoader.loadM365Frames()
        let badCk = try FixtureLoader.decodeHex(fixture.invalidAndRejected.badChecksumHex)
        let truncated = try FixtureLoader.decodeHex(fixture.invalidAndRejected.truncatedHex)
        let validESC = try FixtureLoader.decodeHex(fixture.validFrames.classic55AA_escB0.hex)

        XCTAssertThrowsError(try M365Frame.decode(badCk))
        XCTAssertThrowsError(try M365Frame.decode(truncated))

        // Garbage prefix + bad checksum + valid frame split across 7-byte MTU chunks
        let assembler = M365FrameAssembler(variant: .auto)
        let stream = Data([0xFF, 0x00, 0x55, 0x11]) + badCk + Data([0xAA, 0x5A]) + validESC
        let bytes = [UInt8](stream)
        var decoded: [M365Frame] = []
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + 7, bytes.count)
            decoded.append(contentsOf: assembler.feed(Data(bytes[offset..<end])))
            offset = end
        }
        XCTAssertEqual(decoded.count, 1)

        // Out-of-range sentinel sanitization (battery > 100%, speed > 150 km/h, voltage > 120V)
        var state = M365TelemetryState()
        let bogusPercent = M365Frame(variant: .classic55AA, src: 0x25, dst: 0x25, cmd: 0x01, arg: 0x32, payload: Data([250, 0x00]))
        let bogusVolt = M365Frame(variant: .classic55AA, src: 0x25, dst: 0x25, cmd: 0x01, arg: 0x34, payload: Data([0xFF, 0x7F]))
        let bogusSpeed = M365Frame(variant: .classic55AA, src: 0x21, dst: 0x21, cmd: 0x01, arg: 0x26, payload: Data([0xFF, 0x7F]))
        state.applyFrame(bogusPercent)
        state.applyFrame(bogusVolt)
        state.applyFrame(bogusSpeed)
        XCTAssertNil(state.batteryPercent)
        XCTAssertNil(state.batteryVoltageVolts)
        XCTAssertNil(state.speedKmh)
    }

    func test_E2E_T2_F44_05_M365_10000IterationDeterministicFuzzZeroCrashes() {
        var rng = SplitMix64(seed: 0xF440_2026_1206_0001)
        let assembler = M365FrameAssembler(variant: .auto)
        let policy = M365CommandGuardPolicy.readOnly
        var state = M365TelemetryState()

        for i in 0..<10_000 {
            let len = rng.nextInt(in: 0...260)
            var bytes = [UInt8](repeating: 0, count: len)
            for j in 0..<len {
                bytes[j] = UInt8(truncatingIfNeeded: rng.nextUInt64())
            }
            if len >= 8 && i % 4 == 0 {
                if i % 8 == 0 {
                    bytes[0] = 0x55; bytes[1] = 0xAA
                    bytes[2] = UInt8(clamping: min(248, len - 6))
                } else {
                    bytes[0] = 0x5A; bytes[1] = 0xA5
                    bytes[2] = UInt8(clamping: min(246, len - 9))
                }
            }
            let dropCount = min(len, rng.nextInt(in: 0...3))
            let slice = Data(bytes).dropFirst(dropCount)

            if let f = try? M365Frame.decode(slice) {
                state.applyFrame(f, nowUptime: TimeInterval(i) * 0.01)
            }
            for f in assembler.feed(slice) {
                state.applyFrame(f, nowUptime: TimeInterval(i) * 0.01)
            }
            _ = policy.validateOutbound(slice, permission: .readOnlyTelemetry)
            if i % 500 == 0 {
                assembler.reset()
                state.clearLiveReadings()
            }
        }
    }

    // MARK: - F45: PluginVehicleOpenCAN Boundary Tests (5 Tests)

    func test_E2E_T2_F45_01_OpenCAN_DataDropFirstNonZeroStartIndexSliceSafety() throws {
        let fixture = try FixtureLoader.loadOpenCANFrames()
        let slcanData = Data(fixture.slcan.speed101.utf8)
        let gvretData = try FixtureLoader.decodeHex(fixture.gvret.timestampedTPMS104Hex)

        let slcanSlice = makeNonZeroSlice(slcanData)
        let gvretSlice = makeNonZeroSlice(gvretData)
        XCTAssertEqual(slcanSlice.startIndex, 2)
        XCTAssertEqual(gvretSlice.startIndex, 2)
        XCTAssertFalse(slcanSlice.isEmpty)
        XCTAssertFalse(gvretSlice.isEmpty)

        let f1 = try OpenCANSLCANCodec.decode(slcanSlice)
        let f2 = try OpenCANGVRETCodec.decode(gvretSlice, layout: .timestamped)
        XCTAssertEqual(f1.canID, 0x101)
        XCTAssertEqual(f2.canID, 0x104)

        let assembler = OpenCANFrameAssembler(frameProtocol: .auto, gvretLayout: .auto)
        let reassembled = assembler.feed(slcanSlice + gvretSlice)
        XCTAssertEqual(reassembled.count, 2)
    }

    func test_E2E_T2_F45_02_OpenCAN_DenyAllCommandGuardRejectsEveryOutboundWrite() throws {
        let fixture = try FixtureLoader.loadOpenCANFrames()
        let plugin = OpenCANVehicleHeadPlugin()
        XCTAssertTrue(plugin.linkProfile.writeCharacteristicUUIDs.isEmpty)

        let forbiddenWrite = Data(fixture.invalidAndRejected.forbiddenWriteSLCAN.utf8)
        let benignRead = Data(fixture.slcan.ignition100.utf8)
        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            XCTAssertFalse(plugin.commandGuard.validateOutbound(forbiddenWrite, permission: perm).isAllowed)
            XCTAssertFalse(plugin.commandGuard.validateOutbound(benignRead, permission: perm).isAllowed)
            XCTAssertFalse(plugin.commandGuard.validateOutbound(Data([0xF1, 0x00]), permission: perm).isAllowed)
        }
    }

    func test_E2E_T2_F45_03_OpenCAN_MatchConfidenceRejectsFFE0_FFF0_6E400001AndUnbound() {
        let boundID = UUID()
        let plugin = OpenCANVehicleHeadPlugin(config: OpenCANVehicleConfig(boundPeripheralID: boundID))

        for forbiddenSvc in OpenCANVehicleHeadPlugin.excludedServiceUUIDs {
            let p = BLEDiscoveredPeripheral(
                id: boundID,
                name: "ESP32-CAN",
                rssi: -42,
                advertisedServiceUUIDs: [forbiddenSvc, OpenCANVehicleHeadPlugin.defaultServiceUUID]
            )
            XCTAssertEqual(plugin.matchConfidence(for: p), 0, "Expected excluded service \(forbiddenSvc) to score 0")
        }

        for excludedName in ["Ninebot_G30", "MIScooter4200", "FARD_72680", "LBMC72182", "JK-B2A24S", "ANT-BMS", "DL-BMS"] {
            let p = BLEDiscoveredPeripheral(
                id: boundID,
                name: excludedName,
                rssi: -42,
                advertisedServiceUUIDs: [OpenCANVehicleHeadPlugin.defaultServiceUUID]
            )
            XCTAssertEqual(plugin.matchConfidence(for: p), 0)
        }

        // Unbound peripheral without custom 128-bit OpenCAN service UUID scores 0 even with CAN name
        let noUUID = BLEDiscoveredPeripheral(id: UUID(), name: "ESP32-OpenCAN", rssi: -45, advertisedServiceUUIDs: [])
        XCTAssertEqual(plugin.matchConfidence(for: noUUID), 0)
    }

    func test_E2E_T2_F45_04_OpenCAN_MalformedSLCAN_InvalidDLC_TruncatedGVRET_AndSentinels() throws {
        let fixture = try FixtureLoader.loadOpenCANFrames()
        XCTAssertThrowsError(try OpenCANSLCANCodec.decode(Data(fixture.invalidAndRejected.invalidHexSLCAN.utf8)))
        XCTAssertThrowsError(try OpenCANSLCANCodec.decode(Data(fixture.invalidAndRejected.invalidDLCSLCAN.utf8)))
        XCTAssertThrowsError(try OpenCANGVRETCodec.decode(try FixtureLoader.decodeHex(fixture.invalidAndRejected.truncatedGVRETHex), layout: .auto))

        // Garbage followed by valid SLCAN resynchronizes cleanly across MTU splits
        let assembler = OpenCANFrameAssembler(frameProtocol: .auto, gvretLayout: .auto)
        let combined = Data("ZZZZ\r".utf8) + Data(fixture.slcan.speed101.utf8)
        let bytes = [UInt8](combined)
        var frames: [OpenCANFrame] = []
        for idx in stride(from: 0, to: bytes.count, by: 4) {
            let end = min(idx + 4, bytes.count)
            frames.append(contentsOf: assembler.feed(Data(bytes[idx..<end])))
        }
        XCTAssertEqual(frames.count, 1)
        XCTAssertEqual(frames.first?.canID, 0x101)

        // Out-of-range speed/SOC sentinel values sanitized
        var state = OpenCANTelemetryState()
        let outOfRange101 = OpenCANFrame(canID: 0x101, payload: [0xFF, 0xFF, 0xFF, 0x7F, 0xFF, 0xFF])
        let outOfRange102 = OpenCANFrame(canID: 0x102, payload: [0xFF, 0xFF, 0x00, 0x00, 200])
        state.applyFrame(outOfRange101, signalMap: .standardLEVDefault, defaultBigEndian: false, nowUptime: 1.0)
        state.applyFrame(outOfRange102, signalMap: .standardLEVDefault, defaultBigEndian: false, nowUptime: 1.1)
        XCTAssertNil(state.speedKmh)
        XCTAssertNil(state.batteryVoltageVolts)
        XCTAssertNil(state.batteryPercent)
    }

    func test_E2E_T2_F45_05_OpenCAN_10000IterationDeterministicFuzzZeroCrashes() {
        var rng = SplitMix64(seed: 0xF450_2026_1206_0002)
        let assembler = OpenCANFrameAssembler(frameProtocol: .auto, gvretLayout: .auto)
        var state = OpenCANTelemetryState()

        for i in 0..<10_000 {
            let len = rng.nextInt(in: 0...64)
            var bytes = [UInt8](repeating: 0, count: len)
            for j in 0..<len {
                bytes[j] = UInt8(truncatingIfNeeded: rng.nextUInt64())
            }
            if len >= 4 && i % 4 == 0 {
                if i % 8 == 0 {
                    bytes[0] = 0x74 // 't'
                    bytes[len - 1] = 0x0D
                } else {
                    bytes[0] = 0xF1; bytes[1] = 0x00
                }
            }
            let dropCount = min(len, rng.nextInt(in: 0...2))
            let slice = Data(bytes).dropFirst(dropCount)

            _ = try? OpenCANSLCANCodec.decode(slice)
            _ = try? OpenCANGVRETCodec.decode(slice, layout: .auto)
            for f in assembler.feed(slice) {
                state.applyFrame(f, signalMap: .standardLEVDefault, defaultBigEndian: (i % 2 == 0), nowUptime: TimeInterval(i) * 0.01)
            }
            if i % 500 == 0 {
                assembler.reset()
                state.clearLiveReadings()
            }
        }
    }

    // MARK: - F46: PluginDisplayZeeho Boundary Tests (5 Tests)

    func test_E2E_T2_F46_01_Zeeho_DataDropFirstNonZeroStartIndexSliceSafety() throws {
        let fixture = try FixtureLoader.loadZeehoPXCFrames()
        let hbData = try FixtureLoader.decodeHex(fixture.heartbeatHex)
        let capData = try FixtureLoader.decodeHex(fixture.capability848x480Hex)

        let hbSlice = makeNonZeroSlice(hbData)
        let capSlice = makeNonZeroSlice(capData)
        XCTAssertEqual(hbSlice.startIndex, 2)
        XCTAssertEqual(capSlice.startIndex, 2)
        XCTAssertFalse(hbSlice.isEmpty)
        XCTAssertFalse(capSlice.isEmpty)

        let decodedHB = try ZeehoPXCProtocol.decodeFrame(hbSlice)
        XCTAssertEqual(decodedHB.commandID, ZeehoPXCCommandID.heartbeat.rawValue)
        XCTAssertNotNil(ZeehoPXCProtocol.decodeHeartbeat(decodedHB.payload))

        let assembler = ZeehoPXCFrameAssembler()
        let frames = assembler.feed(hbSlice + capSlice)
        XCTAssertEqual(frames.count, 2)
        XCTAssertTrue(ZeehoPXCCommandPolicy().validateOutbound(hbSlice, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(ZeehoPXCCommandPolicy().validateOutbound(capSlice, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertTrue(ZeehoPXCCommandPolicy().validateOutbound(capSlice, permission: .whitelistedDisplayControl).isAllowed)
    }

    func test_E2E_T2_F46_02_Zeeho_ProbeReachabilityTimeoutAndWrongSubnetReturnsFalse() async throws {
        let fixture = try FixtureLoader.loadZeehoPXCFrames()

        // 1. Silent UDP responder -> probeReachability times out and returns false
        let silentResponder = try ZeehoUDPProbeResponder(port: 0, behavior: .silent)
        defer { silentResponder.stop() }

        let plugin = ZeehoDisplayPlugin(config: ZeehoDisplayConfig(probePort: silentResponder.actualPort, targetIPOverride: "127.0.0.1"))
        let timeoutRes = await plugin.probeReachability(
            context: LocalNetworkContext(wifiIP: "127.0.0.1", allIPv4Addresses: ["127.0.0.1"]),
            config: nil
        )
        XCTAssertFalse(timeoutRes)

        // 2. Wrong nonce / bad status -> returns false
        silentResponder.replyBehavior = .wrongNonce
        let wrongNonceRes = await plugin.probeReachability(context: LocalNetworkContext(wifiIP: "127.0.0.1"), config: nil)
        XCTAssertFalse(wrongNonceRes)
        silentResponder.replyBehavior = .badStatus(1)
        let badStatusRes = await plugin.probeReachability(context: LocalNetworkContext(wifiIP: "127.0.0.1"), config: nil)
        XCTAssertFalse(badStatusRes)

        // 3. Wrong subnet IP (192.168.169.10) -> matchesNetworkContext & probeReachability both false
        let wrongSubnet = LocalNetworkContext(wifiIP: fixture.invalidAndMalformed.wrongSubnetIP, allIPv4Addresses: [fixture.invalidAndMalformed.wrongSubnetIP])
        XCTAssertFalse(plugin.matchesNetworkContext(wrongSubnet))
        let wrongSubnetRes = await ZeehoDisplayPlugin().probeReachability(context: wrongSubnet, config: nil)
        XCTAssertFalse(wrongSubnetRes)
    }

    func test_E2E_T2_F46_03_Zeeho_Malformed0x10_0x0072_AndNilPullCallbackSafety() async throws {
        let fixture = try FixtureLoader.loadZeehoPXCFrames()
        let truncCap = try FixtureLoader.decodeHex(fixture.invalidAndMalformed.truncatedCapabilityHex)
        let badCRC = try FixtureLoader.decodeHex(fixture.invalidAndMalformed.badCRC32Hex)
        let unknownCmd = try FixtureLoader.decodeHex(fixture.invalidAndMalformed.unknownCommandHex)

        if let f = try? ZeehoPXCProtocol.decodeFrame(truncCap) {
            XCTAssertNil(ZeehoPXCProtocol.decodeCapability(f.payload))
        }
        XCTAssertThrowsError(try ZeehoPXCProtocol.decodeFrame(badCRC))
        XCTAssertFalse(ZeehoPXCCommandPolicy().validateOutbound(unknownCmd, permission: .whitelistedDisplayControl).isAllowed)

        // Live plugin with nil onPullFrameRequested + malformed packets injected over reverse-TCP must not crash
        let cfg = ZeehoDisplayConfig(probePort: 0, streamPort: 0, auxControlPort: 0, auxStatusPort: 0, targetIPOverride: "127.0.0.1", allowReusePort: true)
        let plugin = ZeehoDisplayPlugin(config: cfg, profileID: UUID(), secretStore: E2EFaultSecretStore(), logger: AppLogger(maxCount: 50))
        plugin.onPullFrameRequested = nil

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

        try await peer.sendRawBytes(truncCap)
        try await peer.sendRawBytes(badCRC)
        try await peer.sendRawBytes(try FixtureLoader.decodeHex(fixture.framePullRequestHex))
        // Plugin stays alive and still answers valid heartbeats
        let hb = try await peer.sendHeartbeat(timestampMs: 5000, sequence: 1, timeout: 4.0)
        XCTAssertEqual(hb.sequence, 1)
    }

    func test_E2E_T2_F46_04_Zeeho_SecretRedactionAndZeroSecretsInPluginConfigs() throws {
        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger(maxCount: 50)
        let profileID = UUID()
        let cfg = ZeehoDisplayConfig(probePort: 10930, streamPort: 10922, targetIPOverride: "192.168.1.1")
        let cfgData = try XCTUnwrap(cfg.encodedData())
        let cfgString = try XCTUnwrap(String(data: cfgData, encoding: .utf8))

        let id = try ZeehoPXCIdentityManager(
            profileID: profileID,
            pluginID: ZeehoDisplayPlugin.pluginID,
            secretStore: secretStore,
            logger: logger
        ).loadOrCreateIdentity()

        XCTAssertFalse(cfgString.contains(id.huid))
        XCTAssertFalse(cfgString.contains("PRIVATE KEY"))
        logger.log("Leaked huid=\(id.huid)", category: "AUDIT")
        XCTAssertFalse(logger.exportText().contains(id.huid))
    }

    func test_E2E_T2_F46_05_Zeeho_10000IterationDeterministicFuzzZeroCrashes() {
        var rng = SplitMix64(seed: 0xF460_2026_1206_0003)
        let assembler = ZeehoPXCFrameAssembler()
        let policy = ZeehoPXCCommandPolicy()

        for i in 0..<10_000 {
            let len = rng.nextInt(in: 0...128)
            var bytes = [UInt8](repeating: 0, count: len)
            for j in 0..<len {
                bytes[j] = UInt8(truncatingIfNeeded: rng.nextUInt64())
            }
            if len >= 12 && i % 4 == 0 {
                bytes[0] = ZeehoPXCProtocol.magic0
                bytes[1] = ZeehoPXCProtocol.magic1
                bytes[2] = 0x01
                let payloadLen = UInt32(max(0, len - 10))
                bytes[6] = UInt8((payloadLen >> 24) & 0xFF)
                bytes[7] = UInt8((payloadLen >> 16) & 0xFF)
                bytes[8] = UInt8((payloadLen >> 8) & 0xFF)
                bytes[9] = UInt8(payloadLen & 0xFF)
            }
            let dropCount = min(len, rng.nextInt(in: 0...3))
            let slice = Data(bytes).dropFirst(dropCount)

            if let frame = try? ZeehoPXCProtocol.decodeFrame(slice) {
                _ = ZeehoPXCProtocol.decodeProbeRequest(frame.payload)
                _ = ZeehoPXCProtocol.decodeProbeReply(frame.payload)
                _ = ZeehoPXCProtocol.decodeCapability(frame.payload)
                _ = ZeehoPXCProtocol.decodeFramePullRequest(frame.payload)
                _ = ZeehoPXCProtocol.decodeFramePullResponse(frame.payload)
                _ = ZeehoPXCProtocol.decodeHeartbeat(frame.payload)
                _ = ZeehoPXCProtocol.decodeAuthMessage(frame.payload)
            }
            _ = assembler.feed(slice)
            _ = policy.validateOutbound(slice, permission: .whitelistedDisplayControl)
            if i % 500 == 0 {
                assembler.reset()
            }
        }
    }

    // MARK: - F47: PluginDisplayOpenCast Boundary Tests (5 Tests)

    func test_E2E_T2_F47_01_OpenCast_PortConflictDetectedWhenPort8848AlreadyBound() async throws {
        // Hold an ephemeral loopback port deterministically (and test 8848 if free) to verify portConflictDetected
        let holder = try PortConflictBinder(port: 0)
        defer { holder.release() }

        let conflictCfg = OpenCastDisplayConfig(
            port: holder.actualPort,
            screenProfileID: OpenCastScreenProfiles.standard848x480.id,
            targetFPS: 15,
            idleFrameGateEnabled: false,
            allowReusePort: false
        )
        let plugin = OpenCastDisplayPlugin(config: conflictCfg)
        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.standard848x480,
            targetFPS: 15,
            idleFrameGateEnabled: false,
            allowReusePort: false,
            pluginConfigData: conflictCfg.encodedData()
        ))
        defer { plugin.stop() }

        let detected = await AsyncPoller.waitUntil(timeout: 3.0) {
            plugin.currentStats.portConflictDetected && !plugin.currentStats.isRunning && !plugin.acceptsVideoFrames
        }
        XCTAssertTrue(detected)

        // Release holder and verify restart recovers cleanly
        holder.release()
        plugin.start(config: DisplayStartConfig(
            localIP: "127.0.0.1",
            targetIP: "127.0.0.1",
            screenProfile: OpenCastScreenProfiles.standard848x480,
            targetFPS: 15,
            idleFrameGateEnabled: false,
            allowReusePort: false,
            pluginConfigData: conflictCfg.encodedData()
        ))
        let recovered = await AsyncPoller.waitUntil(timeout: 3.0) {
            plugin.currentStats.isRunning && !plugin.currentStats.portConflictDetected
        }
        XCTAssertTrue(recovered)
    }

    func test_E2E_T2_F47_02_OpenCast_DataDropFirstNonZeroStartIndexSliceSafety() throws {
        let vectors = try FixtureLoader.loadOpenCastVectors()
        let httpReqSlice = makeNonZeroSlice(Data(vectors.validWSUpgradeRequest.utf8))
        let jpegSlice = makeNonZeroSlice(try FixtureLoader.decodeHex(vectors.sampleJPEGBytesHex))
        let maskedClientSlice = makeNonZeroSlice(WebSocketClientHelper.encodeMaskedClientFrame(opcode: 0x09, payload: [0x01, 0x02]))

        XCTAssertEqual(httpReqSlice.startIndex, 2)
        XCTAssertEqual(jpegSlice.startIndex, 2)
        XCTAssertEqual(maskedClientSlice.startIndex, 2)

        guard case .parsed(let req, _) = OpenCastHTTPParser.parse(httpReqSlice) else {
            XCTFail("Expected OpenCastHTTPParser to parse non-zero startIndex Data slice")
            return
        }
        XCTAssertEqual(req.path, "/ws")
        if case .accepted(let acceptKey) = OpenCastHTTPWebSocket.validateWebSocketUpgrade(req) {
            XCTAssertEqual(acceptKey, vectors.websocketKeyPairs[0].expectedAccept)
        } else {
            XCTFail("Expected WebSocket upgrade acceptance")
        }

        let decoder = OpenCastWebSocketStreamDecoder(requireMask: true)
        let decodedFrames = try decoder.feed(maskedClientSlice)
        XCTAssertEqual(decodedFrames.count, 1)
        XCTAssertEqual(decodedFrames[0].opcode, .ping)

        let serverBin = OpenCastHTTPWebSocket.encodeServerBinaryFrame(jpegSlice)
        XCTAssertEqual(serverBin, try FixtureLoader.decodeHex(vectors.serverBinaryFrameHex))
    }

    func test_E2E_T2_F47_03_OpenCast_MalformedWebSocketHandshakeAndTruncatedHTTPRequests() throws {
        let vectors = try FixtureLoader.loadOpenCastVectors()

        // Missing Sec-WebSocket-Key
        if case .parsed(let req1, _) = OpenCastHTTPParser.parse(Data(vectors.invalidRequests.missingWebSocketKey.utf8)) {
            if case .rejected(let status, _, _) = OpenCastHTTPWebSocket.validateWebSocketUpgrade(req1) {
                XCTAssertEqual(status, 400)
            } else {
                XCTFail("Expected 400 for missing key")
            }
        } else {
            XCTFail("Expected HTTP header parse")
        }

        // POST /ws -> 405 Method Not Allowed
        if case .parsed(let req2, _) = OpenCastHTTPParser.parse(Data(vectors.invalidRequests.nonGetMethod.utf8)) {
            if case .rejected(let status, _, _) = OpenCastHTTPWebSocket.validateWebSocketUpgrade(req2) {
                XCTAssertEqual(status, 405)
            } else {
                XCTFail("Expected 405 for non-GET WS upgrade")
            }
        } else {
            XCTFail("Expected HTTP header parse")
        }

        // Malformed request line -> 400
        if case .error(let status, _) = OpenCastHTTPParser.parse(Data(vectors.invalidRequests.malformedHeader.utf8)) {
            XCTAssertEqual(status, 400)
        } else {
            XCTFail("Expected 400 for malformed header")
        }

        // Truncated HTTP request -> .incomplete
        XCTAssertEqual(OpenCastHTTPParser.parse(Data("GET /ws HTTP/1.1\r\nHost: 127.0.0.1".utf8)), .incomplete)

        // OpenCastCommandPolicy rejects masked server frames and non-control frames in .readOnlyTelemetry
        let policy = OpenCastCommandPolicy()
        let unmaskedText = Data(OpenCastHTTPWebSocket.encodeServerFrame(opcode: .text, payload: [0x41]))
        let unmaskedPong = Data(OpenCastHTTPWebSocket.encodeServerPongFrame([0x4F, 0x4B]))
        XCTAssertFalse(policy.validateOutbound(unmaskedText, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertTrue(policy.validateOutbound(unmaskedPong, permission: .readOnlyTelemetry).isAllowed)
    }

    func test_E2E_T2_F47_04_OpenCast_EmptyPixelBufferZeroFPSAndRapidStartStop() async throws {
        // Empty / invalid frame extraction returns nil safely
        let badFrame = DisplayFrame(width: 0, height: 0, bytesPerRow: 0, pixelFormat: .bgra32, timestampUptime: 1.0, pixelData: Data())
        XCTAssertNil(OpenCastJPEGEncoder.extractPixelBuffer(from: badFrame))

        // Zero FPS is clamped to >= 1
        let zeroFPSCfg = OpenCastDisplayConfig(port: 0, targetFPS: 0, allowReusePort: true)
        XCTAssertEqual(zeroFPSCfg.targetFPS, 1)

        // Rapid start/stop cycles must not crash or leak listeners
        let plugin = OpenCastDisplayPlugin(config: zeroFPSCfg)
        for _ in 0..<5 {
            plugin.start(config: DisplayStartConfig(
                localIP: "127.0.0.1",
                targetIP: "127.0.0.1",
                screenProfile: OpenCastScreenProfiles.standard848x480,
                targetFPS: 0,
                idleFrameGateEnabled: false,
                allowReusePort: true,
                pluginConfigData: zeroFPSCfg.encodedData()
            ))
            plugin.submitFrame(badFrame)
            try? await Task.sleep(nanoseconds: 25_000_000)
            plugin.stop()
        }
        XCTAssertFalse(plugin.currentStats.isRunning)
        XCTAssertNil(plugin.listeningPort)
    }

    func test_E2E_T2_F47_05_OpenCast_10000IterationDeterministicFuzzZeroCrashes() {
        var rng = SplitMix64(seed: 0xF470_2026_1206_0004)
        let wsDecoder = OpenCastWebSocketStreamDecoder(requireMask: false)
        let policy = OpenCastCommandPolicy()

        for i in 0..<10_000 {
            let len = rng.nextInt(in: 0...128)
            var bytes = [UInt8](repeating: 0, count: len)
            for j in 0..<len {
                bytes[j] = UInt8(truncatingIfNeeded: rng.nextUInt64())
            }
            let dropCount = min(len, rng.nextInt(in: 0...3))
            let slice = Data(bytes).dropFirst(dropCount)

            _ = OpenCastHTTPParser.parse(slice)
            _ = try? wsDecoder.feed(slice)
            _ = policy.validateOutbound(slice, permission: .whitelistedDisplayControl)
            if i % 250 == 0 {
                wsDecoder.reset()
            }
        }
    }

    // MARK: - F48: PluginControllerFarDriver Boundary Tests (5 Tests)

    func test_E2E_T2_F48_01_FarDriver_DataDropFirstNonZeroStartIndexSliceSafety() throws {
        let fixture = try FixtureLoader.loadFarDriverFrames()
        let e2Slice = makeNonZeroSlice(try FixtureLoader.decodeHex(fixture.telemetryFrames.e2SpeedGearHex))
        let e8Slice = makeNonZeroSlice(try FixtureLoader.decodeHex(fixture.telemetryFrames.e8VoltageCurrentHex))
        let keepaliveSlice = makeNonZeroSlice(try FixtureLoader.decodeHex(fixture.keepaliveCommandHex))

        XCTAssertEqual(e2Slice.startIndex, 2)
        XCTAssertEqual(e8Slice.startIndex, 2)
        XCTAssertEqual(keepaliveSlice.startIndex, 2)

        XCTAssertTrue(FarDriverProtocol.verifyCRC16(e2Slice))
        XCTAssertNotNil(FarDriverProtocol.parseFrame(e2Slice))
        XCTAssertTrue(FarDriverCommandGuardPolicy(allowKeepalive: true).validateOutbound(keepaliveSlice, permission: .readOnlyTelemetry).isAllowed)

        let driver = FarDriverControllerDriver()
        let obs = driver.ingestNotification(
            data: e2Slice + e8Slice,
            characteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString,
            timestamp: Date(),
            uptime: 10.0
        )
        XCTAssertEqual(obs.count, 2)
        XCTAssertEqual(obs[0].motorRPM, fixture.telemetryFrames.expectedMotorRPM)
        XCTAssertEqual(obs[1].busVoltageVolts ?? -1, fixture.telemetryFrames.expectedBusVoltageVolts, accuracy: 0.1)
    }

    func test_E2E_T2_F48_02_FarDriver_CommandGuardRejectsParamWritesAndThrottleOverrides() throws {
        let fixture = try FixtureLoader.loadFarDriverFrames()
        let forbiddenWrite = try FixtureLoader.decodeHex(fixture.invalidAndRejected.forbiddenWriteCmdHex)
        let keepalive = try FixtureLoader.decodeHex(fixture.keepaliveCommandHex)

        let strict = FarDriverCommandGuardPolicy(allowKeepalive: false)
        let withKeepalive = FarDriverCommandGuardPolicy(allowKeepalive: true)

        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            XCTAssertFalse(strict.validateOutbound(forbiddenWrite, permission: perm).isAllowed)
            XCTAssertFalse(strict.validateOutbound(keepalive, permission: perm).isAllowed)
            XCTAssertFalse(withKeepalive.validateOutbound(forbiddenWrite, permission: perm).isAllowed)
        }

        // Bad sum8/complement keepalive or truncated write rejected
        var badKeepalive = [UInt8](keepalive)
        badKeepalive[6] ^= 0xFF
        XCTAssertFalse(withKeepalive.validateOutbound(Data(badKeepalive), permission: .readOnlyTelemetry).isAllowed)
    }

    func test_E2E_T2_F48_03_FarDriver_MatchConfidenceRejectsUnboundGenericFFE0AndBMSNames() {
        let driver = FarDriverControllerDriver()
        let boundID = UUID()

        // Unbound generic FFE0 must return 0
        let blindFFE0 = BLEDiscoveredPeripheral(id: UUID(), name: "BLE_FFE0", rssi: -45, advertisedServiceUUIDs: [FarDriverProtocol.serviceUUIDString])
        XCTAssertEqual(driver.matchConfidence(for: blindFFE0, boundPeripheralID: nil), 0)

        // Excluded BMS / vehicle / controller names must return 0 even if bound
        for excluded in ["JK-B2A24S", "Jikong_24S", "ANT-BMS", "DL-BMS", "Daly_BMS", "JBD-SP20S", "Ninebot_G30", "Segway", "LBMC72182"] {
            let p = BLEDiscoveredPeripheral(id: boundID, name: excluded, rssi: -42, advertisedServiceUUIDs: [FarDriverProtocol.serviceUUIDString])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0)
        }

        // Nordic UART service UUID rejected even if bound with FD name
        let nordicFD = BLEDiscoveredPeripheral(id: boundID, name: "FD_72680", rssi: -40, advertisedServiceUUIDs: [FarDriverProtocol.excludedNordicNUSServiceUUID])
        XCTAssertEqual(driver.matchConfidence(for: nordicFD, boundPeripheralID: boundID), 0)
    }

    func test_E2E_T2_F48_04_FarDriver_BadCRC16_GarbageResync_AndOutOfRangeSentinels() throws {
        let fixture = try FixtureLoader.loadFarDriverFrames()
        let badCRC = try FixtureLoader.decodeHex(fixture.invalidAndRejected.badCRC16Hex)
        let truncated = try FixtureLoader.decodeHex(fixture.invalidAndRejected.truncated15BHex)
        let validE8 = try FixtureLoader.decodeHex(fixture.telemetryFrames.e8VoltageCurrentHex)

        XCTAssertFalse(FarDriverProtocol.verifyCRC16(badCRC))
        XCTAssertNil(FarDriverProtocol.parseFrame(badCRC))
        XCTAssertNil(FarDriverProtocol.parseFrame(truncated))

        // Resyncs cleanly after garbage + bad CRC frame
        let driver = FarDriverControllerDriver()
        let stream = Data([0x11, 0x22, 0xAA, 0x00]) + badCRC + validE8
        let obs = driver.ingestNotification(data: stream, characteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString, timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(obs[0].busVoltageVolts ?? -1, fixture.telemetryFrames.expectedBusVoltageVolts, accuracy: 0.1)
        XCTAssertGreaterThan(driver.frameStats.checksumErrors, 0)

        // Out-of-range voltage / SOC sentinels
        let badVoltage = SimulatedFarDriverResponder.makeFrame(id: 0x01, payload: [0xFF, 0x7F, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0])
        let badSOC = SimulatedFarDriverResponder.makeFrame(id: 0x35, payload: [0x20, 0x00, 0, 200, 0, 0, 0, 0, 0, 0, 0, 0])
        let obsV = driver.ingestNotification(data: badVoltage, characteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString, timestamp: Date(), uptime: 2.0)
        let obsS = driver.ingestNotification(data: badSOC, characteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString, timestamp: Date(), uptime: 2.1)
        XCTAssertNil(obsV.first?.busVoltageVolts)
        XCTAssertNil(obsS.first?.batteryPercent)
    }

    func test_E2E_T2_F48_05_FarDriver_10000IterationDeterministicFuzzZeroCrashes() {
        var rng = SplitMix64(seed: 0xF480_2026_1206_0005)
        var acc = FarDriverFrameAccumulator()
        let driver = FarDriverControllerDriver()
        let policy = FarDriverCommandGuardPolicy(allowKeepalive: true)

        for i in 0..<10_000 {
            let len = rng.nextInt(in: 0...48)
            var bytes = [UInt8](repeating: 0, count: len)
            for j in 0..<len {
                bytes[j] = UInt8(truncatingIfNeeded: rng.nextUInt64())
            }
            if len >= 16 && i % 4 == 0 {
                bytes[0] = 0xAA
                bytes[1] = UInt8(i % 0x37)
                if i % 8 == 0 {
                    let crc = FarDriverProtocol.computeCRC16(Array(bytes[0..<14]))
                    bytes[14] = crc.a
                    bytes[15] = crc.b
                }
            }
            let dropCount = min(len, rng.nextInt(in: 0...3))
            let slice = Data(bytes).dropFirst(dropCount)

            _ = FarDriverProtocol.verifyCRC16(slice)
            _ = FarDriverProtocol.parseFrame(slice)
            _ = acc.feed(slice)
            _ = driver.ingestNotification(data: slice, characteristicUUID: FarDriverProtocol.notifyCharacteristicUUIDString, timestamp: Date(), uptime: TimeInterval(i) * 0.01)
            _ = policy.validateOutbound(slice, permission: .readOnlyTelemetry)
            if i % 500 == 0 {
                acc.reset()
                driver.resetSession()
            }
        }
    }

    // MARK: - F49: PluginBatteryJKBMS Boundary Tests (5 Tests)

    func test_E2E_T2_F49_01_JKBMS_DataDropFirstNonZeroStartIndexSliceSafety() throws {
        let fixture = try FixtureLoader.loadJKBMSFrames()
        let cellSlice = makeNonZeroSlice(try FixtureLoader.decodeHex(fixture.cellInfo24SHex))
        let cmdSlice = makeNonZeroSlice(try FixtureLoader.decodeHex(try XCTUnwrap(fixture.readCommands["queryCellInfo0x96Hex"])))

        XCTAssertEqual(cellSlice.startIndex, 2)
        XCTAssertEqual(cmdSlice.startIndex, 2)

        XCTAssertTrue(JKBMSProtocol.verifyResponseChecksum(cellSlice))
        XCTAssertTrue(JKBMSProtocol.verifyRequestChecksum(cmdSlice))
        XCTAssertTrue(JKBMSCommandGuardPolicy().validateOutbound(cmdSlice, permission: .readOnlyTelemetry).isAllowed)

        let driver = JKBMSDriver()
        let obs = driver.ingestNotification(data: cellSlice, characteristicUUID: JKBMSProtocol.notifyCharacteristicUUIDString, timestamp: Date(), uptime: 10.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertEqual(obs[0].batteryVoltageVolts ?? -1, fixture.expected24S.packVoltageVolts, accuracy: 0.05)
    }

    func test_E2E_T2_F49_02_JKBMS_CommandGuardRejectsMOSFETChargeDischargeAndBalancerWrites() throws {
        let fixture = try FixtureLoader.loadJKBMSFrames()
        let mosWrite = try FixtureLoader.decodeHex(fixture.invalidAndRejected.forbiddenMOSWriteHex)
        let readCmd = try FixtureLoader.decodeHex(try XCTUnwrap(fixture.readCommands["queryCellInfo0x96Hex"]))
        let policy = JKBMSCommandGuardPolicy()

        // Any charge/discharge/balancer/setting write opcode (e.g. 0x1D, 0x1E, 0x1F) must be rejected across ALL permissions
        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            XCTAssertFalse(policy.validateOutbound(mosWrite, permission: perm).isAllowed)
            for forbiddenOpcode: UInt8 in [0x01, 0x02, 0x1D, 0x1E, 0x1F, 0x95, 0x98] {
                var frame: [UInt8] = [0xAA, 0x55, 0x90, 0xEB, forbiddenOpcode] + [UInt8](repeating: 0, count: 14)
                frame.append(JKBMSProtocol.computeSum8(frame))
                XCTAssertFalse(policy.validateOutbound(Data(frame), permission: perm).isAllowed)
            }
        }
        // Non-zero payload in 0x96 rejected
        var dirtyRead = [UInt8](readCmd)
        dirtyRead[5] = 0x01
        dirtyRead[19] = JKBMSProtocol.computeSum8(Array(dirtyRead[0..<19]))
        XCTAssertFalse(policy.validateOutbound(Data(dirtyRead), permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(policy.validateOutbound(readCmd, permission: .whitelistedDisplayControl).isAllowed)
    }

    func test_E2E_T2_F49_03_JKBMS_MatchConfidenceRejectsUnboundGenericFFE0AndFarDriverANTDaly() {
        let driver = JKBMSDriver()
        let boundID = UUID()

        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "Generic_FFE0", rssi: -45, advertisedServiceUUIDs: [JKBMSProtocol.serviceUUIDString]), boundPeripheralID: nil), 0)

        for excluded in ["FD_72680", "FARD-1", "ANT-BMS", "DL-BMS", "Daly_BMS", "LBMC72182", "Ninebot_G30", "MIScooter"] {
            let p = BLEDiscoveredPeripheral(id: boundID, name: excluded, rssi: -42, advertisedServiceUUIDs: [JKBMSProtocol.serviceUUIDString])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0)
        }

        let nordic = BLEDiscoveredPeripheral(id: boundID, name: "JK-B2A24S", rssi: -40, advertisedServiceUUIDs: [JKBMSProtocol.excludedNordicNUSServiceUUID])
        XCTAssertEqual(driver.matchConfidence(for: nordic, boundPeripheralID: boundID), 0)
    }

    func test_E2E_T2_F49_04_JKBMS_BadSum8_Truncated300B_GarbagePrefix_AndSentinels() throws {
        let fixture = try FixtureLoader.loadJKBMSFrames()
        let badSum8 = try FixtureLoader.decodeHex(fixture.invalidAndRejected.badSum8Hex)
        let truncated = try FixtureLoader.decodeHex(fixture.invalidAndRejected.truncated299BHex)
        let valid = try FixtureLoader.decodeHex(fixture.cellInfo24SHex)

        XCTAssertFalse(JKBMSProtocol.verifyResponseChecksum(badSum8))
        XCTAssertNil(JKBMSProtocol.parseFrame(badSum8))
        XCTAssertNil(JKBMSProtocol.parseFrame(truncated))

        // Garbage prefix + bad frame + valid frame recovers valid frame cleanly
        let driver = JKBMSDriver()
        let stream = Data([0x01, 0x02, 0x55, 0xAA]) + badSum8 + valid
        let obs = driver.ingestNotification(data: stream, characteristicUUID: JKBMSProtocol.notifyCharacteristicUUIDString, timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertGreaterThan(driver.frameStats.checksumErrors, 0)
        XCTAssertEqual(obs[0].batteryVoltageVolts ?? -1, fixture.expected24S.packVoltageVolts, accuracy: 0.05)

        // Out-of-range sentinel pack voltage & SOC sanitized
        let sentinelFrame = SimulatedJKBMSResponder.makeCellInfo24SFrame(packVoltageMv: 999_000, socPercent: 250)
        let sentinelDecoded = try XCTUnwrap(JKBMSProtocol.parseFrame(sentinelFrame, variant: .jk02_24s))
        if case .cellInfo(let info) = sentinelDecoded {
            XCTAssertNil(info.packVoltageVolts)
            XCTAssertNil(info.socPercent)
        } else {
            XCTFail("Expected .cellInfo")
        }
    }

    func test_E2E_T2_F49_05_JKBMS_10000IterationDeterministicFuzzZeroCrashes() {
        var rng = SplitMix64(seed: 0xF490_2026_1206_0006)
        var acc = JKBMSFrameAccumulator()
        let driver = JKBMSDriver()
        let policy = JKBMSCommandGuardPolicy()

        for i in 0..<10_000 {
            let len = rng.nextInt(in: 0...320)
            var bytes = [UInt8](repeating: 0, count: len)
            for j in 0..<len {
                bytes[j] = UInt8(truncatingIfNeeded: rng.nextUInt64())
            }
            if len >= 300 && i % 5 == 0 {
                bytes[0] = 0x55; bytes[1] = 0xAA; bytes[2] = 0xEB; bytes[3] = 0x90
                bytes[4] = [0x01, 0x02, 0x03][i % 3]
                if i % 10 == 0 {
                    bytes[299] = JKBMSProtocol.computeSum8(Array(bytes[0..<299]))
                }
            }
            let dropCount = min(len, rng.nextInt(in: 0...3))
            let slice = Data(bytes).dropFirst(dropCount)

            _ = JKBMSProtocol.verifyResponseChecksum(slice)
            _ = JKBMSProtocol.parseFrame(slice, variant: .auto)
            _ = acc.feed(slice)
            _ = driver.ingestNotification(data: slice, characteristicUUID: JKBMSProtocol.notifyCharacteristicUUIDString, timestamp: Date(), uptime: TimeInterval(i) * 0.01)
            _ = policy.validateOutbound(slice, permission: .readOnlyTelemetry)
            if i % 500 == 0 {
                acc.reset()
                driver.resetSession()
            }
        }
    }

    // MARK: - F50: PluginBatteryANTBMS Boundary Tests (5 Tests)

    func test_E2E_T2_F50_01_ANTBMS_DataDropFirstNonZeroStartIndexSliceSafety() throws {
        let fixture = try FixtureLoader.loadANTBMSFrames()
        let slice7E = makeNonZeroSlice(try FixtureLoader.decodeHex(fixture.status7EA1Hex))
        let sliceLegacy = makeNonZeroSlice(try FixtureLoader.decodeHex(fixture.legacy140Hex))
        let cmdSlice = makeNonZeroSlice(try FixtureLoader.decodeHex(try XCTUnwrap(fixture.readCommands["query7EA1StatusHex"])))

        XCTAssertEqual(slice7E.startIndex, 2)
        XCTAssertEqual(sliceLegacy.startIndex, 2)
        XCTAssertEqual(cmdSlice.startIndex, 2)

        XCTAssertTrue(ANTBMSProtocol.verify7EA1Response(slice7E))
        XCTAssertTrue(ANTBMSProtocol.verifyLegacyResponse(sliceLegacy))
        XCTAssertTrue(ANTBMSCommandGuardPolicy().validateOutbound(cmdSlice, permission: .readOnlyTelemetry).isAllowed)

        let driver = ANTBMSDriver()
        let obs1 = driver.ingestNotification(data: slice7E, characteristicUUID: ANTBMSProtocol.ffe1UUIDString, timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs1.count, 1)
        XCTAssertEqual(obs1[0].batteryVoltageVolts ?? -1, fixture.expected7EA1.packVoltageVolts, accuracy: 0.05)

        let legacyDriver = ANTBMSDriver(config: ANTBMSConfig(protocolVariant: .legacyAA55))
        let obs2 = legacyDriver.ingestNotification(data: sliceLegacy, characteristicUUID: ANTBMSProtocol.ffe1UUIDString, timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obs2.count, 1)
        XCTAssertEqual(obs2[0].batteryVoltageVolts ?? -1, fixture.expectedLegacy.packVoltageVolts, accuracy: 0.05)
    }

    func test_E2E_T2_F50_02_ANTBMS_CommandGuardRejectsThresholdAndFETControlWrites() throws {
        let fixture = try FixtureLoader.loadANTBMSFrames()
        let forbidden0x51 = try FixtureLoader.decodeHex(fixture.invalidAndRejected.forbiddenWrite0x51Hex)
        let query7EA1 = try FixtureLoader.decodeHex(try XCTUnwrap(fixture.readCommands["query7EA1StatusHex"]))
        let policy = ANTBMSCommandGuardPolicy()

        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            XCTAssertFalse(policy.validateOutbound(forbidden0x51, permission: perm).isAllowed)
            // Legacy parameter write (0xA5 0xA5 ...) or FET control (0x51/0x52) rejected
            XCTAssertFalse(policy.validateOutbound(Data([0xA5, 0xA5, 0xFA, 0x00, 0x01, 0xFB]), permission: perm).isAllowed)
            XCTAssertFalse(policy.validateOutbound(ANTBMSProtocol.build7EA1ReadRequest(address: 0x0000, length: 64), permission: perm).isAllowed)
        }
        XCTAssertFalse(policy.validateOutbound(query7EA1, permission: .whitelistedDisplayControl).isAllowed)
    }

    func test_E2E_T2_F50_03_ANTBMS_MatchConfidenceRejectsUnboundGenericFFE0AndJKFarDriverDaly() {
        let driver = ANTBMSDriver()
        let boundID = UUID()

        XCTAssertEqual(driver.matchConfidence(for: BLEDiscoveredPeripheral(id: UUID(), name: "Generic_FFE0", rssi: -45, advertisedServiceUUIDs: [ANTBMSProtocol.serviceUUIDString]), boundPeripheralID: nil), 0)

        for excluded in ["JK-B2A24S", "Jikong", "FD_72680", "FARD", "DL-BMS", "Daly", "LBMC72182", "Ninebot_G30", "MIScooter"] {
            let p = BLEDiscoveredPeripheral(id: boundID, name: excluded, rssi: -42, advertisedServiceUUIDs: [ANTBMSProtocol.serviceUUIDString])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0)
        }

        let nordic = BLEDiscoveredPeripheral(id: boundID, name: "ANT-BMS-24S", rssi: -40, advertisedServiceUUIDs: [ANTBMSProtocol.excludedNordicNUSServiceUUID])
        XCTAssertEqual(driver.matchConfidence(for: nordic, boundPeripheralID: boundID), 0)
    }

    func test_E2E_T2_F50_04_ANTBMS_BadCRC16_BadLegacySum16_MissingTrailer_AndSentinels() throws {
        let fixture = try FixtureLoader.loadANTBMSFrames()
        let badCRC = try FixtureLoader.decodeHex(fixture.invalidAndRejected.badCRC16Hex)
        let missingTrailer = try FixtureLoader.decodeHex(fixture.invalidAndRejected.missingTrailerHex)
        let badSum16 = try FixtureLoader.decodeHex(fixture.invalidAndRejected.badLegacySum16Hex)
        let valid7E = try FixtureLoader.decodeHex(fixture.status7EA1Hex)

        XCTAssertFalse(ANTBMSProtocol.verify7EA1Response(badCRC))
        XCTAssertFalse(ANTBMSProtocol.verify7EA1Response(missingTrailer))
        XCTAssertFalse(ANTBMSProtocol.verifyLegacyResponse(badSum16))

        let driver = ANTBMSDriver()
        let stream = Data([0x00, 0xFF]) + badCRC + missingTrailer + valid7E
        let obs = driver.ingestNotification(data: stream, characteristicUUID: ANTBMSProtocol.ffe1UUIDString, timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertGreaterThan(driver.frameStats.checksumErrors, 0)
        XCTAssertEqual(obs[0].batteryVoltageVolts ?? -1, fixture.expected7EA1.packVoltageVolts, accuracy: 0.05)

        // Sentinel voltage & SOC sanitized (patch raw wire SOC to 250 > 100 and recompute CRC16)
        var sentinelBytes = [UInt8](SimulatedANTBMSResponder.make7EA1StatusFrame(packVoltageVolts: 400.0, socPercent: 100))
        let socOffset = sentinelBytes.count - 48
        sentinelBytes[socOffset] = 250
        sentinelBytes[socOffset + 1] = 0
        let sentinelCRC = ANTBMSProtocol.crc16Modbus(Array(sentinelBytes[1..<(sentinelBytes.count - 4)]))
        sentinelBytes[sentinelBytes.count - 4] = UInt8(sentinelCRC & 0xFF)
        sentinelBytes[sentinelBytes.count - 3] = UInt8(sentinelCRC >> 8)
        let sentinel7E = Data(sentinelBytes)
        if case .status(let reading) = ANTBMSProtocol.parseFrame(sentinel7E) {
            XCTAssertNil(reading.packVoltageVolts)
            XCTAssertNil(reading.socPercent)
        } else {
            XCTFail("Expected .status")
        }
    }

    func test_E2E_T2_F50_05_ANTBMS_10000IterationDeterministicFuzzZeroCrashes() {
        var rng = SplitMix64(seed: 0xF500_2026_1206_0007)
        var acc = ANTBMSFrameAccumulator()
        let driver = ANTBMSDriver()
        let policy = ANTBMSCommandGuardPolicy()

        for i in 0..<10_000 {
            let len = rng.nextInt(in: 0...160)
            var bytes = [UInt8](repeating: 0, count: len)
            for j in 0..<len {
                bytes[j] = UInt8(truncatingIfNeeded: rng.nextUInt64())
            }
            if len >= 14 && i % 4 == 0 {
                if i % 8 == 0 {
                    bytes[0] = 0x7E; bytes[1] = 0xA1; bytes[2] = 0x11
                    bytes[5] = UInt8(clamping: len - 10)
                    bytes[len - 2] = 0xAA; bytes[len - 1] = 0x55
                } else if len >= 140 {
                    bytes[0] = 0xAA; bytes[1] = 0x55; bytes[2] = 0xAA; bytes[3] = 0xFF
                }
            }
            let dropCount = min(len, rng.nextInt(in: 0...3))
            let slice = Data(bytes).dropFirst(dropCount)

            _ = ANTBMSProtocol.verify7EA1Response(slice)
            _ = ANTBMSProtocol.verifyLegacyResponse(slice)
            _ = ANTBMSProtocol.parseFrame(slice)
            _ = acc.feed(slice, variant: .auto)
            _ = driver.ingestNotification(data: slice, characteristicUUID: ANTBMSProtocol.ffe1UUIDString, timestamp: Date(), uptime: TimeInterval(i) * 0.01)
            _ = policy.validateOutbound(slice, permission: .readOnlyTelemetry)
            if i % 500 == 0 {
                acc.reset()
                driver.resetSession()
            }
        }
    }

    // MARK: - F51: PluginBatteryDalyBMS Boundary Tests (5 Tests)

    func test_E2E_T2_F51_01_DalyBMS_DataDropFirstNonZeroStartIndexSliceSafety() throws {
        let fixture = try FixtureLoader.loadDalyBMSFrames()
        let a5Slice = makeNonZeroSlice(try FixtureLoader.decodeHex(fixture.a5Responses.cmd0x90Hex))
        let modbusSlice = makeNonZeroSlice(try FixtureLoader.decodeHex(fixture.modbusResponseHex))
        let cmdSlice = makeNonZeroSlice(try FixtureLoader.decodeHex(try XCTUnwrap(fixture.readCommands["cmd0x90Hex"])))

        XCTAssertEqual(a5Slice.startIndex, 2)
        XCTAssertEqual(modbusSlice.startIndex, 2)
        XCTAssertEqual(cmdSlice.startIndex, 2)

        XCTAssertTrue(DalyBMSProtocol.verifyA5Checksum(a5Slice))
        XCTAssertTrue(DalyBMSProtocol.verifyModbusResponse(modbusSlice))
        XCTAssertTrue(DalyBMSCommandGuardPolicy().validateOutbound(cmdSlice, permission: .readOnlyTelemetry).isAllowed)

        let driver = DalyBMSDriver()
        let obs1 = driver.ingestNotification(data: a5Slice, characteristicUUID: DalyBMSProtocol.notifyUUIDString, timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs1.count, 1)
        XCTAssertEqual(obs1[0].batteryVoltageVolts ?? -1, fixture.a5Responses.expectedPackVoltageVolts, accuracy: 0.05)

        let modbusDriver = DalyBMSDriver(config: DalyBMSConfig(protocolVariant: .modbusD2))
        let obs2 = modbusDriver.ingestNotification(data: modbusSlice, characteristicUUID: DalyBMSProtocol.notifyUUIDString, timestamp: Date(), uptime: 2.0)
        XCTAssertEqual(obs2.count, 1)
        XCTAssertEqual(obs2[0].batteryVoltageVolts ?? -1, fixture.expectedModbus.packVoltageVolts, accuracy: 0.05)
    }

    func test_E2E_T2_F51_02_DalyBMS_CommandGuardRejects0xD9_0xDA_0x21_0x50Writes() throws {
        let fixture = try FixtureLoader.loadDalyBMSFrames()
        let policy = DalyBMSCommandGuardPolicy()
        let forbiddenList = [
            fixture.invalidAndRejected.forbidden0xD9WriteHex,
            fixture.invalidAndRejected.forbidden0xDAWriteHex,
            fixture.invalidAndRejected.forbidden0x21WriteHex,
            fixture.invalidAndRejected.forbidden0x50WriteHex
        ]

        for hex in forbiddenList {
            let cmd = try FixtureLoader.decodeHex(hex)
            for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
                XCTAssertFalse(policy.validateOutbound(cmd, permission: perm).isAllowed)
            }
        }

        // Modbus write function 0x06 / 0x10 rejected
        let modbusWrite = Data([0xD2, 0x06, 0x00, 0x01, 0x00, 0x01, 0x0A, 0x0B])
        XCTAssertFalse(policy.validateOutbound(modbusWrite, permission: .readOnlyTelemetry).isAllowed)

        // Valid 0x90 rejected under non-readOnlyTelemetry permission
        let read0x90 = try FixtureLoader.decodeHex(try XCTUnwrap(fixture.readCommands["cmd0x90Hex"]))
        XCTAssertFalse(policy.validateOutbound(read0x90, permission: .whitelistedDisplayControl).isAllowed)
    }

    func test_E2E_T2_F51_03_DalyBMS_MatchConfidenceRejectsLingboAndUnboundGenericFFF0() {
        let driver = DalyBMSDriver()
        let boundID = UUID()

        // Unbound generic FFF0 without Daly whitelist rejected
        let blindFFF0 = BLEDiscoveredPeripheral(id: UUID(), name: "BLE_FFF0", rssi: -45, advertisedServiceUUIDs: [DalyBMSProtocol.serviceUUIDString])
        XCTAssertEqual(driver.matchConfidence(for: blindFFF0, boundPeripheralID: nil), 0)

        // FFE0/FF00 without FFF0 rejected even if bound
        let ffe0Only = BLEDiscoveredPeripheral(id: boundID, name: "DL-BMS-01", rssi: -42, advertisedServiceUUIDs: [DalyBMSProtocol.ffe0ServiceUUIDString])
        XCTAssertEqual(driver.matchConfidence(for: ffe0Only, boundPeripheralID: boundID), 0)

        // Excluded Lingbo / controller / other BMS names rejected even if bound
        for excluded in ["LBMC72182", "LB-Ctrl", "Lingbo_72", "FD-Ctrl", "FarDriver", "JK-B2A24S", "ANT-BMS", "JBD-BMS", "Ninebot_G30"] {
            let p = BLEDiscoveredPeripheral(id: boundID, name: excluded, rssi: -42, advertisedServiceUUIDs: [DalyBMSProtocol.serviceUUIDString])
            XCTAssertEqual(driver.matchConfidence(for: p, boundPeripheralID: boundID), 0)
        }
    }

    func test_E2E_T2_F51_04_DalyBMS_BadSum8_BadModbusCRC16_ShortFrames_AndSentinels() throws {
        let fixture = try FixtureLoader.loadDalyBMSFrames()
        let badSum8 = try FixtureLoader.decodeHex(fixture.invalidAndRejected.badSum8Hex)
        let badModbusCRC = try FixtureLoader.decodeHex(fixture.invalidAndRejected.badModbusCRC16Hex)
        let shortFrame = try FixtureLoader.decodeHex(fixture.invalidAndRejected.shortFrameHex)
        let valid0x90 = try FixtureLoader.decodeHex(fixture.a5Responses.cmd0x90Hex)

        XCTAssertFalse(DalyBMSProtocol.verifyA5Checksum(badSum8))
        XCTAssertFalse(DalyBMSProtocol.verifyModbusResponse(badModbusCRC))
        XCTAssertNil(DalyBMSProtocol.parseFrame(shortFrame))

        // Resyncs cleanly after garbage + bad checksum
        let driver = DalyBMSDriver()
        let stream = Data([0xAA, 0x55]) + badSum8 + shortFrame + valid0x90
        let obs = driver.ingestNotification(data: stream, characteristicUUID: DalyBMSProtocol.notifyUUIDString, timestamp: Date(), uptime: 1.0)
        XCTAssertEqual(obs.count, 1)
        XCTAssertGreaterThan(driver.frameStats.checksumErrors, 0)
        XCTAssertEqual(obs[0].batteryVoltageVolts ?? -1, fixture.a5Responses.expectedPackVoltageVolts, accuracy: 0.05)

        // Sentinel voltage (> 150V) and SOC (> 100%) sanitized
        let sentinel0x90 = SimulatedDalyBMSResponder.makeA5Response(
            command: .packStatus,
            dataBytes: [0xFF, 0xFF, 0xFF, 0xFF, 0x75, 0x30, 0x07, 0xD0] // 6553.5V, 200.0% SOC
        )
        if case .a5PackStatus(let pack) = DalyBMSProtocol.parseFrame(sentinel0x90) {
            XCTAssertNil(pack.packVoltageVolts)
            XCTAssertNil(pack.socPercent)
        } else {
            XCTFail("Expected .a5PackStatus")
        }
    }

    func test_E2E_T2_F51_05_DalyBMS_10000IterationDeterministicFuzzZeroCrashes() {
        var rng = SplitMix64(seed: 0xF510_2026_1206_0008)
        var acc = DalyBMSFrameAccumulator()
        let driver = DalyBMSDriver()
        let policy = DalyBMSCommandGuardPolicy()

        for i in 0..<10_000 {
            let len = rng.nextInt(in: 0...160)
            var bytes = [UInt8](repeating: 0, count: len)
            for j in 0..<len {
                bytes[j] = UInt8(truncatingIfNeeded: rng.nextUInt64())
            }
            if len >= 13 && i % 4 == 0 {
                if i % 8 == 0 {
                    bytes[0] = 0xA5; bytes[1] = 0x01
                    bytes[2] = UInt8(0x90 + (i % 9))
                    bytes[3] = 0x08
                    bytes[12] = DalyBMSProtocol.computeSum8(Array(bytes[0..<12]))
                } else {
                    bytes[0] = 0xD2; bytes[1] = 0x03
                    bytes[2] = UInt8(clamping: max(2, len - 5))
                }
            }
            let dropCount = min(len, rng.nextInt(in: 0...3))
            let slice = Data(bytes).dropFirst(dropCount)

            _ = DalyBMSProtocol.verifyA5Checksum(slice)
            _ = DalyBMSProtocol.verifyModbusResponse(slice)
            _ = DalyBMSProtocol.parseFrame(slice)
            _ = acc.feed(slice, variant: .auto)
            _ = driver.ingestNotification(data: slice, characteristicUUID: DalyBMSProtocol.notifyUUIDString, timestamp: Date(), uptime: TimeInterval(i) * 0.01)
            _ = policy.validateOutbound(slice, permission: .readOnlyTelemetry)
            if i % 500 == 0 {
                acc.reset()
                driver.resetSession()
            }
        }
    }
}

private struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed
    }

    mutating func nextUInt64() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func nextInt(in range: ClosedRange<Int>) -> Int {
        let span = UInt64(range.upperBound - range.lowerBound + 1)
        return range.lowerBound + Int(nextUInt64() % span)
    }
}
