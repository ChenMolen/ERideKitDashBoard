import Foundation
import XCTest
import ERideDomain
import ERideRadio
import ERideCore
import PluginControllerLingbo
import PluginVehicleNinebot
import PluginDisplayNinebot
import E2ETestSupport

final class AreaA8PluginsBoundaryTests: XCTestCase {

    // MARK: - E2E_T2_A8_01 (F31)

    func test_E2E_T2_A8_01_LingboRejectsBlindGenericFFF0AllowsBoundUUID() {
        let driver = LingboControllerDriver()

        let genericID = UUID()
        let genericFFF0 = BLEDiscoveredPeripheral(
            id: genericID,
            name: "Generic_BLE_Module",
            rssi: -45,
            advertisedServiceUUIDs: ["FFF0", "FFE0"]
        )
        // Unbound generic FFF0/FFE0 device without a Lingbo whitelist name MUST be rejected (confidence == 0)
        XCTAssertEqual(driver.matchConfidence(for: genericFFF0, boundPeripheralID: nil), 0)

        // Explicitly binding that peripheral UUID allows matching (confidence == 100)
        XCTAssertEqual(driver.matchConfidence(for: genericFFF0, boundPeripheralID: genericID), 100)

        // Excluded Ninebot/BMS name keywords are rejected even with FFF0
        let ninebotNamed = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "Ninebot_FFF0",
            rssi: -40,
            advertisedServiceUUIDs: ["FFF0"]
        )
        XCTAssertEqual(driver.matchConfidence(for: ninebotNamed, boundPeripheralID: nil), 0)

        // Restricted NUS service UUID is rejected even if bound or whitelisted by name
        let nusNamedLB = BLEDiscoveredPeripheral(
            id: genericID,
            name: "LBMC72182",
            rssi: -40,
            advertisedServiceUUIDs: [LingboProtocol.excludedNordicNUSServiceUUID]
        )
        XCTAssertEqual(driver.matchConfidence(for: nusNamedLB, boundPeripheralID: genericID), 0)

        // Genuine whitelisted Lingbo name with FFF0 scores 90
        let genuineLingbo = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "LBMC72182_V3",
            rssi: -40,
            advertisedServiceUUIDs: ["FFF0"]
        )
        XCTAssertEqual(driver.matchConfidence(for: genuineLingbo, boundPeripheralID: nil), 90)
    }

    // MARK: - E2E_T2_A8_02 (F31)

    func test_E2E_T2_A8_02_LingboDataDropFirst2NonZeroSliceStartIndex() throws {
        let fixture = try FixtureLoader.loadLingboRealFrames()
        let f1 = try fixture.realFrame1Data()
        let f2 = try fixture.realFrame2Data()
        let coeff = try fixture.realCoeffData()

        let prefix = Data([0xDE, 0xAD])
        let f1Slice = (prefix + f1).dropFirst(2)
        let f2Slice = (prefix + f2).dropFirst(2)
        let coeffSlice = (prefix + coeff).dropFirst(2)
        let cmdSlice = (prefix + LingboProtocol.queryFOCMonitor).dropFirst(2)

        XCTAssertEqual(f1Slice.startIndex, 2)
        XCTAssertEqual(coeffSlice.startIndex, 2)
        XCTAssertEqual(cmdSlice.startIndex, 2)

        XCTAssertTrue(LingboProtocol.verifyChecksum(f1Slice))
        XCTAssertEqual(LingboCommandGuardPolicy().validateOutbound(cmdSlice, permission: .readOnlyTelemetry), .allowed)

        let parsedCoeff = try XCTUnwrap(LingboProtocol.parseMotorCoeff(coeffSlice))
        XCTAssertEqual(parsedCoeff.iBase, fixture.realCoeffExpected.iBase)
        XCTAssertEqual(parsedCoeff.vBaseVolts ?? -1, fixture.realCoeffExpected.vBaseVolts, accuracy: 0.01)

        let parsed1 = try XCTUnwrap(LingboProtocol.parseFOCMonitor(
            f1Slice,
            circumferenceMeters: 0.8286,
            motorIBase: parsedCoeff.iBase
        ))
        XCTAssertEqual(Int(parsed1.rpm ?? -1), fixture.realFrame1Expected.rpm)
        XCTAssertEqual(parsed1.vdc ?? -1, fixture.realFrame1Expected.vdc, accuracy: 0.01)
        XCTAssertEqual(parsed1.idc ?? -1, fixture.realFrame1Expected.idc, accuracy: 0.02)
        XCTAssertEqual(parsed1.gear, fixture.realFrame1Expected.gear)
        XCTAssertEqual(parsed1.faultFlags, fixture.realFrame1Expected.faultFlags)

        // Frame accumulator & driver ingestion with non-zero Data slice startIndex
        var acc = LingboFrameAccumulator()
        let reassembled = acc.feed(f2Slice)
        XCTAssertEqual(reassembled.count, 1)

        let driver = LingboControllerDriver()
        let obs = driver.ingestNotification(
            data: coeffSlice + f2Slice,
            characteristicUUID: LingboProtocol.notifyUUIDString,
            timestamp: Date(timeIntervalSince1970: 1_760_000_000),
            uptime: 100.0
        )
        XCTAssertEqual(obs.count, 2)
        XCTAssertEqual(obs.last?.motorRPM, fixture.realFrame2Expected.rpm)
        XCTAssertEqual(obs.last?.busVoltageVolts ?? -1, fixture.realFrame2Expected.vdc, accuracy: 0.01)
    }

    // MARK: - E2E_T2_A8_03 (F31, F32)

    func test_E2E_T2_A8_03_LingboAndNinebot10000IterationFuzzZeroCrashes() throws {
        var rng = SplitMix64(seed: 0xE2E2_2026_1205_0001)
        let lingboPolicy = LingboCommandGuardPolicy()
        let lingboDriver = LingboControllerDriver()
        var lingboAcc = LingboFrameAccumulator()

        // 10,000-iteration Lingbo protocol + accumulator + slice fuzz
        for i in 0..<10_000 {
            let count = rng.nextInt(in: 0...140)
            var bytes = [UInt8](repeating: 0, count: count)
            for j in 0..<count {
                bytes[j] = UInt8(truncatingIfNeeded: rng.nextUInt64())
            }
            if count >= 6 && i % 3 == 0 {
                bytes[0] = 0xAA
                bytes[1] = 0x55
                if i % 6 == 0 {
                    let cmds: [UInt8] = [0x01, 0x20, 0x22, 0x41, 0x60, 0x62]
                    bytes[3] = cmds[i % cmds.count]
                    bytes[2] = UInt8(clamping: count - 3)
                    bytes[count - 1] = LingboProtocol.checksum(of: Array(bytes[0..<(count - 1)]))
                }
            }
            let dropCount = min(count, rng.nextInt(in: 0...3))
            let slice = Data(bytes).dropFirst(dropCount)

            _ = LingboProtocol.verifyChecksum(slice)
            _ = LingboProtocol.parseFOCMonitor(slice, circumferenceMeters: 1.36)
            _ = LingboProtocol.parseMotorCoeff(slice)
            _ = LingboProtocol.parseControllerBasic(slice)
            _ = lingboPolicy.validateOutbound(slice, permission: .readOnlyTelemetry)
            _ = lingboAcc.feed(slice)
            _ = lingboDriver.ingestNotification(
                data: slice,
                characteristicUUID: LingboProtocol.notifyUUIDString,
                timestamp: Date(timeIntervalSince1970: 1_760_000_000),
                uptime: TimeInterval(i) * 0.01
            )
            if i % 250 == 0 {
                lingboAcc.reset()
                lingboDriver.resetSession()
            }
        }

        // 10,000-iteration Ninebot Enc2 frame, assembler, cipher, adv, TPMS, policy, and register fuzz
        let nbAssembler = NinebotEnc2Assembler()
        let nbCipher = NinebotEnc2Cipher()
        nbCipher.setKey(Data(repeating: 0xA5, count: 16), Data(repeating: 0x5A, count: 16))
        var nbTelemetry = NinebotVehicleTelemetry()
        var lastPower: Bool?

        for i in 0..<10_000 {
            let count = rng.nextInt(in: 0...265)
            var bytes = [UInt8](repeating: 0, count: count)
            for j in 0..<count {
                bytes[j] = UInt8(truncatingIfNeeded: rng.nextUInt64())
            }
            if count >= 9 && i % 3 == 0 {
                bytes[0] = 0x5A
                bytes[1] = 0xA5
                if i % 6 == 0 {
                    let payloadLen = min(NinebotEnc2Frame.maxPayload, count - 9)
                    bytes[2] = UInt8(payloadLen)
                }
            }
            let dropCount = min(count, rng.nextInt(in: 0...4))
            let slice = Data(bytes).dropFirst(dropCount)

            if let frame = try? NinebotEnc2Frame.decode(slice) {
                _ = nbTelemetry.applyRegisterReply(frame, nowUptime: TimeInterval(i) * 0.01, lastKnownMainPowerOn: &lastPower)
            }
            _ = nbAssembler.feed(slice)
            _ = try? nbCipher.decrypt(slice)
            if slice.count >= 5 && slice.count <= 250 {
                _ = try? nbCipher.encrypt(slice)
            }
            _ = NinebotAdvInfo.parse(slice, rssi: -60)
            _ = TirePressureReading.decodeNinebot0x8A(slice)
            _ = NinebotCommandPolicy.telemetryOnly.validateOutbound(slice, permission: .whitelistedDisplayControl)
            _ = NinebotCommandPolicy.pairingSession.validateOutbound(slice, permission: .explicitUserPairing)
            if let text = String(data: slice, encoding: .utf8) {
                _ = NinebotCredential.parseJSON(text)
            }
            if i % 250 == 0 {
                nbAssembler.reset()
            }
        }
    }

    // MARK: - E2E_T2_A8_04 (F32)

    func test_E2E_T2_A8_04_NinebotTelemetrySessionRejects0x5CAndNoSendRawHex() async throws {
        // 1. NinebotCommandPolicy.telemetryOnly strictly rejects 0x5C across ALL BLELinkPermissions
        let pairing0x5C = NinebotEnc2Frame(dst: 0x04, cmd: 0x5C, idx: 0x00, payload: Data(repeating: 0xAA, count: 16)).encode()
        for perm in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            let res = NinebotCommandPolicy.telemetryOnly.validateOutbound(pairing0x5C, permission: perm)
            XCTAssertFalse(res.isAllowed, "telemetryOnly must reject 0x5C under \(perm)")
        }

        // Under .readOnlyTelemetry, TFT 0x71 and native overlay 0x06 are also rejected
        let tftStart = NinebotTFTProjectionCommand.start(.standard).makeFrame().encode()
        let overlay = NinebotNativeOverlayCommand.makeFrame(isLight: true).encode()
        XCTAssertFalse(NinebotCommandPolicy.telemetryOnly.validateOutbound(tftStart, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(NinebotCommandPolicy.telemetryOnly.validateOutbound(overlay, permission: .readOnlyTelemetry).isAllowed)

        // 2. Operational NinebotTelemetrySession completes 0x5B -> 0x5D -> 0x01 without ever transmitting 0x5C
        let broker = MockBLERadioBroker()
        let peripheralID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: "Ninebot_Safe",
            rssi: -44,
            advertisedServiceUUIDs: [NinebotTelemetrySession.nordicServiceUUID]
        ))

        let cred = NinebotCredential(
            snHex: "N2GTC2401A0001",
            pwdHex: NinebotHex.encode(Data(0xA0..<0xB0)),
            btName: "Ninebot_Safe",
            peripheralUUID: peripheralID.uuidString,
            nusChannel: .nordic,
            bleBoardAddr: 0x04
        )
        let profile = VehicleProfile.template(name: "Ninebot Safe", vehiclePluginID: NinebotTelemetrySession.pluginID)
        let store = E2EFaultSecretStore()
        try NinebotCredentialStorage.save(cred, profileID: profile.id, secretStore: store)

        let responder = SimulatedNinebotVehicleResponder(
            broker: broker,
            btName: "Ninebot_Safe",
            storedPassword: Data(0xA0..<0xB0)
        )
        responder.start()
        defer { responder.stop() }

        let session = NinebotTelemetrySession()
        session.start(profile: profile, broker: broker, secretStore: store, logger: AppLogger(maxCount: 50))
        defer { session.stop() }

        let authed = await AsyncPoller.waitUntil(timeout: 4.0) {
            session.isAuthenticated && !responder.receivedRegisterReads.isEmpty
        }
        XCTAssertTrue(authed)
        XCTAssertFalse(responder.receivedCommands.contains(0x5C))
        XCTAssertTrue(responder.receivedCommands.contains(0x5B))
        XCTAssertTrue(responder.receivedCommands.contains(0x5D))

        // Verify the underlying MockBLELinkSession opened by NinebotTelemetrySession uses telemetryOnly policy & rejects 0x5C
        let mockLink = try XCTUnwrap(broker.session(for: .vehicleHead))
        XCTAssertThrowsError(try mockLink.write(Data(repeating: 0x00, count: 16), auditFrame: pairing0x5C, to: NinebotTelemetrySession.nordicWriteUUID)) { err in
            guard case BLERadioError.commandRejected = err else {
                XCTFail("Expected commandRejected for 0x5C on telemetry session, got \(err)")
                return
            }
        }
    }

    // MARK: - E2E_T2_A8_05 (F8, F32)

    func test_E2E_T2_A8_05_NinebotOutOfRangeSentinelsAndUnknownNUSChannel() throws {
        var telemetry = NinebotVehicleTelemetry()
        var lastMainPower: Bool?

        func replyFrame(src: UInt8, idx: UInt8, payload: [UInt8]) -> NinebotEnc2Frame {
            NinebotEnc2Frame(src: src, dst: NinebotEnc2Frame.appAddress, cmd: 0x01, idx: idx, payload: Data(payload))
        }

        // 1. Out-of-range / 0xFFFF sentinels must be ignored (not overwrite with garbage)
        // Battery % > 100
        telemetry.applyRegisterReply(replyFrame(src: 0x01, idx: 0xB5, payload: [101, 0x00]), nowUptime: 1.0, lastKnownMainPowerOn: &lastMainPower)
        telemetry.applyRegisterReply(replyFrame(src: 0x01, idx: 0xB5, payload: [0xFF, 0x00]), nowUptime: 1.1, lastKnownMainPowerOn: &lastMainPower)
        XCTAssertNil(telemetry.originalBatteryPercent)

        // Voltage 0xFFFF, 19.99V (< 20V), 120.01V (> 120V)
        telemetry.applyRegisterReply(replyFrame(src: 0x01, idx: 0x33, payload: [0xFF, 0xFF]), nowUptime: 1.2, lastKnownMainPowerOn: &lastMainPower)
        telemetry.applyRegisterReply(replyFrame(src: 0x01, idx: 0x33, payload: [0xCF, 0x07]), nowUptime: 1.3, lastKnownMainPowerOn: &lastMainPower) // 1999 = 19.99V
        telemetry.applyRegisterReply(replyFrame(src: 0x01, idx: 0x33, payload: [0xE1, 0x2E]), nowUptime: 1.4, lastKnownMainPowerOn: &lastMainPower) // 12001 = 120.01V
        XCTAssertNil(telemetry.vehicleVoltageV)

        // Exact voltage bounds 20.00V (2000 = 0x07D0) and 120.00V (12000 = 0x2EE0) are accepted
        telemetry.applyRegisterReply(replyFrame(src: 0x01, idx: 0x33, payload: [0xD0, 0x07]), nowUptime: 1.5, lastKnownMainPowerOn: &lastMainPower)
        XCTAssertEqual(telemetry.vehicleVoltageV ?? -1, 20.0, accuracy: 0.001)
        telemetry.applyRegisterReply(replyFrame(src: 0x01, idx: 0x33, payload: [0xE0, 0x2E]), nowUptime: 1.6, lastKnownMainPowerOn: &lastMainPower)
        XCTAssertEqual(telemetry.vehicleVoltageV ?? -1, 120.0, accuracy: 0.001)

        // Range 0xFFFF, 0, >= 500km (5000 = 0x1388)
        telemetry.applyRegisterReply(replyFrame(src: 0x01, idx: 0xAF, payload: [0xFF, 0xFF]), nowUptime: 1.7, lastKnownMainPowerOn: &lastMainPower)
        telemetry.applyRegisterReply(replyFrame(src: 0x01, idx: 0xAF, payload: [0x00, 0x00]), nowUptime: 1.8, lastKnownMainPowerOn: &lastMainPower)
        telemetry.applyRegisterReply(replyFrame(src: 0x01, idx: 0xAF, payload: [0x88, 0x13]), nowUptime: 1.9, lastKnownMainPowerOn: &lastMainPower)
        XCTAssertNil(telemetry.bestRangeKm)

        // Reference speed 0xFFFF and 300.1 km/h (3001 = 0x0BB9)
        telemetry.applyRegisterReply(replyFrame(src: 0x01, idx: 0x26, payload: [0xFF, 0xFF]), nowUptime: 2.0, lastKnownMainPowerOn: &lastMainPower)
        telemetry.applyRegisterReply(replyFrame(src: 0x01, idx: 0x26, payload: [0xB9, 0x0B]), nowUptime: 2.1, lastKnownMainPowerOn: &lastMainPower)
        XCTAssertNil(telemetry.referenceDashSpeedKmh)

        // Power sentinels: standardWatts 0x7FFF & 0x8000; deciWattsSPD 0xFFFF & 6500.1W (65001 = 0xFDE9)
        telemetry.applyRegisterReply(replyFrame(src: 0x01, idx: 0xBD, payload: [0xFF, 0x7F]), powerDecodingMode: .standardWatts, nowUptime: 2.2, lastKnownMainPowerOn: &lastMainPower)
        telemetry.applyRegisterReply(replyFrame(src: 0x01, idx: 0xBD, payload: [0x00, 0x80]), powerDecodingMode: .standardWatts, nowUptime: 2.3, lastKnownMainPowerOn: &lastMainPower)
        telemetry.applyRegisterReply(replyFrame(src: 0x01, idx: 0xBD, payload: [0xFF, 0xFF]), powerDecodingMode: .deciWattsSPD, nowUptime: 2.4, lastKnownMainPowerOn: &lastMainPower)
        telemetry.applyRegisterReply(replyFrame(src: 0x01, idx: 0xBD, payload: [0xE9, 0xFD]), powerDecodingMode: .deciWattsSPD, nowUptime: 2.5, lastKnownMainPowerOn: &lastMainPower)
        XCTAssertNil(telemetry.powerWatts)

        // TPMS short payload & all-zero sentinel
        XCTAssertNil(TirePressureReading.decodeNinebot0x8A(Data([0x01, 0x02, 0x03])))
        let zeroTPMS = try XCTUnwrap(TirePressureReading.decodeNinebot0x8A(Data(repeating: 0, count: 10)))
        XCTAssertFalse(zeroTPMS.hasSamples)

        // 2. Unknown nus_channel in legacy JSON and Codable decodes cleanly with nusChannel == nil while preserving pwdHex
        let unknownNusText = try FixtureLoader.loadString(named: "legacy_ninebot_unknown_nus.json")
        let parsedLegacy = try XCTUnwrap(NinebotCredential.parseJSON(unknownNusText))
        XCTAssertTrue(parsedLegacy.isValid)
        XCTAssertNil(parsedLegacy.nusChannel)
        XCTAssertEqual(parsedLegacy.pwdHex.count, 32)
        XCTAssertEqual(parsedLegacy.snHex, "303030305445535430303032")

        let codableUnknownJSON = Data("""
        {
          "snHex": "N2GTC2401A0001",
          "pwdHex": "\(parsedLegacy.pwdHex)",
          "btName": "Ninebot_Future",
          "nusChannel": "future_channel_v9",
          "createdAt": "bad-date-string"
        }
        """.utf8)
        let decodedCred = try JSONDecoder().decode(NinebotCredential.self, from: codableUnknownJSON)
        XCTAssertTrue(decodedCred.isValid)
        XCTAssertNil(decodedCred.nusChannel)
        XCTAssertEqual(decodedCred.btName, "Ninebot_Future")
    }

    // MARK: - E2E_T2_A8_06 (F33)

    func test_E2E_T2_A8_06_NinebotDisplayInvalidJPEGAndTruncatedHeartbeat() throws {
        // 1. NinebotJPEGPacketizer rejects empty, short, missing SOI, and missing EOI frames
        let jpegPkt = NinebotJPEGPacketizer(ssrc: 0x1234_5678)
        let invalidJPEGs: [Data] = [
            Data(),
            Data([0xFF, 0xD8, 0xFF]),
            Data([0x00, 0xD8, 0xFF, 0xD9]),
            Data([0xFF, 0xD8, 0x00, 0x00])
        ]
        for bad in invalidJPEGs {
            XCTAssertThrowsError(try jpegPkt.packets(for: bad, timestamp: 100)) { err in
                XCTAssertEqual(err as? NinebotProtocolError, .invalidJPEG)
            }
        }
        let validMinimalJPEG = Data([0xFF, 0xD8, 0x11, 0x22, 0xFF, 0xD9])
        let rtpPackets = try jpegPkt.packets(for: validMinimalJPEG, timestamp: 1234)
        XCTAssertEqual(rtpPackets.count, 1)
        XCTAssertEqual(rtpPackets[0].count, NinebotJPEGPacketizer.headerSize + validMinimalJPEG.count)

        // 2. NinebotH264Packetizer truncated / wrong-magic heartbeat replies return nil
        XCTAssertNil(NinebotH264Packetizer.heartbeatReplyCounter(Data()))
        XCTAssertNil(NinebotH264Packetizer.heartbeatReplyCounter(Data(repeating: 0, count: 19)))
        XCTAssertNil(NinebotH264Packetizer.heartbeatReplyCounter(Data(repeating: 0, count: 21)))
        XCTAssertNil(NinebotH264Packetizer.sevenInchHeartbeatReply(Data(repeating: 0, count: 20)))
        XCTAssertNil(NinebotH264Packetizer.sevenInchHeartbeatReply(Data(repeating: 0, count: 23)))

        var valid5InReply: [UInt8] = [
            0x85, 0xCC, 0x00, 0x04,
            0x00, 0x00, 0x00, 0x01,
            0x00, 0x00, 0x00, 0x00,
            0x2A, 0x00, 0x00, 0x00, // counter = 42 LE
            0x02, 0x00, 0x00, 0x00
        ]
        XCTAssertEqual(NinebotH264Packetizer.heartbeatReplyCounter(Data(valid5InReply)), 42)
        valid5InReply[0] = 0x00
        XCTAssertNil(NinebotH264Packetizer.heartbeatReplyCounter(Data(valid5InReply)))

        var valid7InReply: [UInt8] = [
            0x85, 0xCC, 0x00, 0x05,
            0x00, 0x00, 0x00, 0x01,
            0x00, 0x00, 0x00, 0x00,
            0x07, 0x00, 0x00, 0x00, // counter = 7 LE
            0x02, 0x00, 0x00, 0x00,
            0x63, 0x00, 0x00, 0x00  // conv = 99 LE
        ]
        let parsed7 = try XCTUnwrap(NinebotH264Packetizer.sevenInchHeartbeatReply(Data(valid7InReply)))
        XCTAssertEqual(parsed7.counter, 7)
        XCTAssertEqual(parsed7.conversation, 99)
        valid7InReply[16] = 0x01
        XCTAssertNil(NinebotH264Packetizer.sevenInchHeartbeatReply(Data(valid7InReply)))

        // 3. H264AnnexB AVCC framing errors
        XCTAssertThrowsError(try H264AnnexB.convertFromAVCC(Data([0x00, 0x00, 0x01]))) { err in
            XCTAssertEqual(err as? NinebotProtocolError, .incompleteAVCCLength)
        }
        XCTAssertThrowsError(try H264AnnexB.convertFromAVCC(Data([0x00, 0x00, 0x00, 0x00]))) { err in
            XCTAssertEqual(err as? NinebotProtocolError, .unknownH264Framing)
        }
        XCTAssertThrowsError(try H264AnnexB.convertFromAVCC(Data([0x00, 0x00, 0x00, 0x05, 0x65]))) { err in
            XCTAssertEqual(err as? NinebotProtocolError, .unknownH264Framing)
        }

        // 4. NinebotDisplayPlugin.extractPixelBuffer rejects invalid frame geometry safely
        let badFrame = DisplayFrame(
            width: 0,
            height: 10,
            bytesPerRow: 0,
            pixelFormat: .bgra32,
            timestampUptime: 1.0,
            pixelData: Data(repeating: 0, count: 40)
        )
        XCTAssertNil(NinebotDisplayPlugin.extractPixelBuffer(from: badFrame))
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
