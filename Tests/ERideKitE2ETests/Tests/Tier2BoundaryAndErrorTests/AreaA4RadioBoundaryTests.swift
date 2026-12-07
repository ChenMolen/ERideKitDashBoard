import Foundation
import XCTest
import ERideDomain
import ERideRadio
import PluginControllerLingbo
import PluginVehicleNinebot
import E2ETestSupport

final class AreaA4RadioBoundaryTests: XCTestCase {

    // MARK: - E2E_T2_A4_01 (F14)

    func test_E2E_T2_A4_01_BLERadioBrokerBlocksNUSOnControllerAndBMSSlots() async {
        let nordicNUS = BLERadioUUID.restrictedUARTServiceUUIDs.first(where: { $0.contains("B5A3") })
            ?? "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
        let ninebotNUS = "6E400001-0000-0000-006E-696E65626F74"
        let shortNUS = "6E400001"

        XCTAssertTrue(BLERadioUUID.isRestrictedUARTService(nordicNUS))
        XCTAssertTrue(BLERadioUUID.isRestrictedUARTService(ninebotNUS))
        XCTAssertTrue(BLERadioUUID.isRestrictedUARTService(shortNUS))
        XCTAssertFalse(BLERadioUUID.isRestrictedUARTService("0000FFF0-0000-1000-8000-00805F9B34FB"))

        let ctrlProfile = LingboControllerDriver().linkProfile
        let bmsProfile = MockSmartBMSDriver().linkProfile
        let headProfile = NinebotTelemetrySession().linkProfile

        // Restricted UART is strictly blocked on .controller and .batteryBMS, allowed on .vehicleHead
        for uart in [nordicNUS, ninebotNUS, shortNUS] {
            XCTAssertNotNil(DeviceLeaseTable.validateDiscoveredServices([uart], for: .controller, profile: ctrlProfile))
            XCTAssertNotNil(DeviceLeaseTable.validateDiscoveredServices([uart], for: .batteryBMS, profile: bmsProfile))
            XCTAssertNil(DeviceLeaseTable.validateDiscoveredServices([uart], for: .vehicleHead, profile: headProfile))
        }

        // MockBLERadioBroker refuses lease and connect() for NUS-advertising peripheral on .controller / .batteryBMS
        let broker = MockBLERadioBroker()
        let nusPeripheralID = UUID()
        let nusPeripheral = BLEDiscoveredPeripheral(
            id: nusPeripheralID,
            name: "Ninebot_NUS_Scooter",
            rssi: -48,
            advertisedServiceUUIDs: [nordicNUS, "FFF0"]
        )
        broker.simulateDiscover(nusPeripheral)

        XCTAssertFalse(broker.acquireLease(peripheralID: nusPeripheralID, for: .controller))
        XCTAssertFalse(broker.acquireLease(peripheralID: nusPeripheralID, for: .batteryBMS))
        XCTAssertNil(broker.leaseHolder(for: nusPeripheralID))

        do {
            let ctrlSession = try broker.openSession(
                slot: .controller,
                profile: ctrlProfile,
                permission: .readOnlyTelemetry,
                guardPolicy: LingboCommandGuardPolicy()
            )
            try await ctrlSession.connect(peripheralID: nusPeripheralID)
            XCTFail("Expected controller connect to reject restricted NUS peripheral")
        } catch let err as BLERadioError {
            guard case .excludedPeripheral = err else {
                XCTFail("Expected excludedPeripheral, got \(err)")
                return
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }

        // Post-connect GATT service discovery revealing hidden NUS on a seemingly generic peripheral also aborts
        let stealthID = UUID()
        let stealthPeripheral = BLEDiscoveredPeripheral(
            id: stealthID,
            name: "StealthDevice",
            rssi: -52,
            advertisedServiceUUIDs: ["FFE0"]
        )
        broker.simulateDiscover(stealthPeripheral)
        broker.setDiscoveredServices([ninebotNUS], for: stealthID)

        do {
            let bmsSession = try broker.openSession(
                slot: .batteryBMS,
                profile: bmsProfile,
                permission: .readOnlyTelemetry,
                guardPolicy: MockSmartBMSCommandGuardPolicy()
            )
            try await bmsSession.connect(peripheralID: stealthID)
            XCTFail("Expected post-connect NUS discovery to abort BMS session")
        } catch let err as BLERadioError {
            guard case .excludedPeripheral = err else {
                XCTFail("Expected excludedPeripheral, got \(err)")
                return
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertNil(broker.leaseHolder(for: stealthID))

        // Vehicle head slot can still lease and connect to the same NUS peripheral
        XCTAssertTrue(broker.acquireLease(peripheralID: nusPeripheralID, for: .vehicleHead))
        XCTAssertEqual(broker.leaseHolder(for: nusPeripheralID), .vehicleHead)
    }

    // MARK: - E2E_T2_A4_02 (F14, F16)

    func test_E2E_T2_A4_02_BLERadioBrokerPreventsCrossSlotFFF0Hijack() async throws {
        let broker = MockBLERadioBroker()
        let sharedPeripheralID = UUID()
        let fff0Peripheral = BLEDiscoveredPeripheral(
            id: sharedPeripheralID,
            name: "LBMC_72182",
            rssi: -45,
            advertisedServiceUUIDs: ["FFF0", "FFE0"]
        )
        let excludedForCtrl = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "JBD-BMS-72V",
            rssi: -40,
            advertisedServiceUUIDs: ["FFE0"]
        )
        broker.simulateDiscover(fff0Peripheral)
        broker.simulateDiscover(excludedForCtrl)

        let ctrlProfile = LingboControllerDriver().linkProfile
        let bmsProfile = MockSmartBMSDriver().linkProfile

        // Controller acquires exclusive lease on shared FFF0 peripheral
        let ctrlSession = try broker.openSession(
            slot: .controller,
            profile: ctrlProfile,
            permission: .readOnlyTelemetry,
            guardPolicy: LingboCommandGuardPolicy()
        )
        try await ctrlSession.connect(peripheralID: sharedPeripheralID)
        XCTAssertEqual(broker.leaseHolder(for: sharedPeripheralID), .controller)

        // BMS slot cannot steal lease or see the leased peripheral in filteredPeripherals
        XCTAssertFalse(broker.acquireLease(peripheralID: sharedPeripheralID, for: .batteryBMS))
        XCTAssertEqual(broker.leaseHolder(for: sharedPeripheralID), .controller)

        let bmsVisible = broker.discoveredPeripherals(for: .batteryBMS, profile: bmsProfile)
        XCTAssertFalse(bmsVisible.contains(where: { $0.id == sharedPeripheralID }))
        XCTAssertTrue(bmsVisible.contains(where: { $0.id == excludedForCtrl.id }))

        let ctrlVisible = broker.discoveredPeripherals(for: .controller, profile: ctrlProfile)
        XCTAssertFalse(ctrlVisible.contains(where: { $0.id == excludedForCtrl.id }))

        do {
            let bmsSession = try broker.openSession(
                slot: .batteryBMS,
                profile: bmsProfile,
                permission: .readOnlyTelemetry,
                guardPolicy: MockSmartBMSCommandGuardPolicy()
            )
            try await bmsSession.connect(peripheralID: sharedPeripheralID)
            XCTFail("Expected leaseDenied when BMS attempts to hijack controller-leased FFF0 peripheral")
        } catch let err as BLERadioError {
            XCTAssertEqual(err, .leaseDenied(peripheralID: sharedPeripheralID, heldBy: .controller))
        }

        // Wrong slot cannot release controller's lease
        broker.releaseLease(peripheralID: sharedPeripheralID, for: .batteryBMS)
        XCTAssertEqual(broker.leaseHolder(for: sharedPeripheralID), .controller)

        // Disconnecting controller releases lease so BMS can now acquire if eligible
        ctrlSession.disconnect()
        XCTAssertNil(broker.leaseHolder(for: sharedPeripheralID))
        XCTAssertTrue(broker.acquireLease(peripheralID: sharedPeripheralID, for: .batteryBMS))
    }

    // MARK: - E2E_T2_A4_03 (F15, F16)

    func test_E2E_T2_A4_03_BLELinkSessionQueueEvictionPreservesPartialOffsetGtZero() async throws {
        // 1. Direct BLEWriteQueue invariant: head packet with offset > 0 is NEVER evicted on overflow
        var queue = BLEWriteQueue(maxDepth: 3)
        let payload1 = Data((0..<50).map { UInt8($0) })
        let payload2 = Data(repeating: 0x22, count: 10)
        let payload3 = Data(repeating: 0x33, count: 10)
        let payload4 = Data(repeating: 0x44, count: 10)
        let payload5 = Data(repeating: 0x55, count: 10)

        let first = queue.enqueue(data: payload1, characteristicUUID: "FFF2", preferredMode: .withoutResponse, negotiatedMaxWriteLength: 20)
        XCTAssertEqual(first.evictedCount, 0)

        // Pop first 20-byte chunk -> packets[0].offset == 20 (> 0)
        let c1 = try XCTUnwrap(queue.nextChunk(canSendWriteWithoutResponse: true))
        XCTAssertEqual(c1.chunk, Data(payload1[0..<20]))
        XCTAssertFalse(c1.isFinalChunkOfPacket)
        XCTAssertEqual(queue.packets.first?.offset, 20)

        XCTAssertEqual(queue.enqueue(data: payload2, characteristicUUID: "FFF2", preferredMode: .withoutResponse, negotiatedMaxWriteLength: 20).evictedCount, 0)
        XCTAssertEqual(queue.enqueue(data: payload3, characteristicUUID: "FFF2", preferredMode: .withoutResponse, negotiatedMaxWriteLength: 20).evictedCount, 0)
        XCTAssertEqual(queue.count, 3)

        // Enqueue 4th and 5th -> must evict index 1 (payload2, payload3) while preserving partial head packet (payload1, offset=20)
        let fourth = queue.enqueue(data: payload4, characteristicUUID: "FFF2", preferredMode: .withoutResponse, negotiatedMaxWriteLength: 20)
        XCTAssertEqual(fourth.evictedCount, 1)
        XCTAssertEqual(queue.packets.first?.id, first.enqueued.id)
        XCTAssertEqual(queue.packets.first?.offset, 20)

        let fifth = queue.enqueue(data: payload5, characteristicUUID: "FFF2", preferredMode: .withoutResponse, negotiatedMaxWriteLength: 20)
        XCTAssertEqual(fifth.evictedCount, 1)
        XCTAssertEqual(queue.count, 3)
        XCTAssertEqual(queue.packets.map(\.data), [payload1, payload4, payload5])

        let c2 = try XCTUnwrap(queue.nextChunk(canSendWriteWithoutResponse: true))
        let c3 = try XCTUnwrap(queue.nextChunk(canSendWriteWithoutResponse: true))
        XCTAssertTrue(c3.isFinalChunkOfPacket)
        XCTAssertEqual(c1.chunk + c2.chunk + c3.chunk, payload1)

        // 2. Through MockBLELinkSession (20-byte ATT MTU, multi-chunk packet + depth > 24 overflow)
        let broker = MockBLERadioBroker()
        let peripheralID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: peripheralID, name: "Ninebot_QueueTest", rssi: -45, advertisedServiceUUIDs: [NinebotTelemetrySession.nordicServiceUUID]))

        let session = try XCTUnwrap(try broker.openSession(
            slot: .vehicleHead,
            profile: NinebotTelemetrySession().linkProfile,
            permission: .readOnlyTelemetry,
            guardPolicy: NinebotCommandPolicy.telemetryOnly
        ) as? MockBLELinkSession)
        session.maxWriteLength = 20
        session.autoPumpWrites = false
        try await session.connect(peripheralID: peripheralID)

        // 26-byte valid 0x5D auth frame splits into 20 + 6 bytes
        let longAuthFrame = NinebotEnc2Frame(dst: 0x04, cmd: 0x5D, idx: 0, payload: Data(repeating: 0xAB, count: 20)).encode()
        XCTAssertGreaterThan(longAuthFrame.count, 20)

        // Enqueue 1st multi-chunk frame and transmit only its first chunk by pausing canSendWriteWithoutResponse after 1 chunk?
        // Note pumpWrites drains while nextChunk != nil; test queueing 30 frames bounded at maxDepth=24 and chunking <= 20B
        for _ in 0..<30 {
            try session.write(longAuthFrame, auditFrame: longAuthFrame, to: NinebotTelemetrySession.nordicWriteUUID)
        }
        XCTAssertEqual(session.queuedPacketCount(), 24)
        session.pumpWrites()
        XCTAssertEqual(session.queuedPacketCount(), 0)
        XCTAssertEqual(session.transmittedChunks.count, 48) // 24 packets * 2 chunks each
        XCTAssertTrue(session.transmittedChunks.allSatisfy { $0.chunk.count <= 20 })
    }

    // MARK: - E2E_T2_A4_04 (F15, F16)

    func test_E2E_T2_A4_04_BLELinkSessionStaleAttemptTokenIgnored() async throws {
        let broker = MockBLERadioBroker()
        let peripheralID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: "LBMC_TokenTest",
            rssi: -46,
            advertisedServiceUUIDs: [LingboProtocol.serviceUUIDString]
        ))

        let session = try XCTUnwrap(try broker.openSession(
            slot: .controller,
            profile: LingboControllerDriver().linkProfile,
            permission: .readOnlyTelemetry,
            guardPolicy: LingboCommandGuardPolicy()
        ) as? MockBLELinkSession)

        let receivedValues = LockedBox<[Data]>([])
        let stateHistory = LockedBox<[BLELinkSessionState]>([])
        session.onValueReceived = { _, data in
            receivedValues.withValue { $0.append(data) }
        }
        session.onStateChanged = { state in
            stateHistory.withValue { $0.append(state) }
        }

        // Attempt 1
        try await session.connect(peripheralID: peripheralID)
        let staleToken = session.activeAttemptToken
        XCTAssertGreaterThan(staleToken, 0)

        // Disconnect and reconnect -> Attempt 2 with new attemptToken
        XCTAssertTrue(session.simulateUnexpectedDisconnect(reason: "rf_drop", attemptToken: staleToken))
        try await session.connect(peripheralID: peripheralID)
        let activeToken = session.activeAttemptToken
        XCTAssertNotEqual(activeToken, staleToken)
        XCTAssertTrue(session.state.isConnected)

        let statesBeforeStale = stateHistory.get().count

        // Stale callbacks carrying staleToken MUST be ignored cleanly
        XCTAssertFalse(session.simulateIncomingValue(
            characteristicUUID: LingboProtocol.notifyUUIDString,
            data: Data([0xAA, 0x55]),
            at: 100.0,
            attemptToken: staleToken
        ))
        XCTAssertNil(session.evaluateSilentWriteTimeout(
            for: LingboProtocol.writeUUIDString,
            at: 200.0,
            attemptToken: staleToken
        ))
        XCTAssertFalse(session.simulateUnexpectedDisconnect(
            reason: "stale_disconnect",
            attemptToken: staleToken
        ))

        XCTAssertTrue(receivedValues.get().isEmpty)
        XCTAssertTrue(session.state.isConnected)
        XCTAssertEqual(stateHistory.get().count, statesBeforeStale)

        // Active token delivers inbound data and flips write mode on silent write timeout
        XCTAssertTrue(session.simulateIncomingValue(
            characteristicUUID: LingboProtocol.notifyUUIDString,
            data: LingboProtocol.queryFOCMonitor,
            at: 100.0,
            attemptToken: activeToken
        ))
        XCTAssertEqual(receivedValues.get().count, 1)

        try session.write(LingboProtocol.queryFOCMonitor, auditFrame: LingboProtocol.queryFOCMonitor, to: LingboProtocol.writeUUIDString)
        // evaluateSilentWriteTimeout requires unanswered write; trigger a fresh write at t=105.0
        session.pumpWrites(at: 105.0)
        // Force an unanswered write via writeQueue pump at t=105.0
        try session.write(LingboProtocol.queryControllerBasic, auditFrame: LingboProtocol.queryControllerBasic, to: LingboProtocol.writeUUIDString)
        XCTAssertEqual(session.currentWriteMode(for: LingboProtocol.writeUUIDString), .withoutResponse)
        let flipped = session.evaluateSilentWriteTimeout(
            for: LingboProtocol.writeUUIDString,
            at: ProcessInfo.processInfo.systemUptime + 10.0,
            attemptToken: activeToken
        )
        XCTAssertEqual(flipped, .withResponse)
    }

    // MARK: - E2E_T2_A4_05 (F15)

    func test_E2E_T2_A4_05_CommandGuardRejectsUnauthorizedWriteBeforeTransmit() async throws {
        let broker = MockBLERadioBroker()
        let lingboID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: lingboID,
            name: "LBMC_Guard",
            rssi: -42,
            advertisedServiceUUIDs: [LingboProtocol.serviceUUIDString]
        ))

        let lingboSession = try XCTUnwrap(try broker.openSession(
            slot: .controller,
            profile: LingboControllerDriver().linkProfile,
            permission: .readOnlyTelemetry,
            guardPolicy: LingboCommandGuardPolicy()
        ) as? MockBLELinkSession)
        try await lingboSession.connect(peripheralID: lingboID)

        let failures = LockedBox<[String]>([])
        lingboSession.onWriteFailure = { _, message in
            failures.withValue { $0.append(message) }
        }

        // Mutating Lingbo command (0x13 write/EEPROM) with valid AA 55 framing & checksum MUST be rejected before transmit
        var writeCmdBytes: [UInt8] = [0xAA, 0x55, 0x03, 0x13, 0x00]
        writeCmdBytes.append(LingboProtocol.checksum(of: writeCmdBytes))
        let mutatingLingbo = Data(writeCmdBytes)

        // Bad checksum on otherwise read-only 0x22
        let badChecksumLingbo = Data([0xAA, 0x55, 0x03, 0x22, 0x00, 0xFF])

        // Non-AA55 garbage
        let garbage = Data([0x01, 0x02, 0x03, 0x04, 0x05])

        for frame in [mutatingLingbo, badChecksumLingbo, garbage] {
            XCTAssertThrowsError(try lingboSession.write(frame, auditFrame: frame, to: LingboProtocol.writeUUIDString)) { err in
                guard case BLERadioError.commandRejected = err else {
                    XCTFail("Expected BLERadioError.commandRejected, got \(err)")
                    return
                }
            }
        }
        XCTAssertEqual(failures.get().count, 3)
        XCTAssertTrue(lingboSession.sentWriteRequests.isEmpty)
        XCTAssertTrue(lingboSession.transmittedChunks.isEmpty)

        // NinebotCommandPolicy.telemetryOnly under .readOnlyTelemetry rejects 0x5C, 0x71, and arbitrary writes before transmit
        let ninebotID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: ninebotID,
            name: "Ninebot_Guard",
            rssi: -44,
            advertisedServiceUUIDs: [NinebotTelemetrySession.nordicServiceUUID]
        ))
        let nbSession = try XCTUnwrap(try broker.openSession(
            slot: .vehicleHead,
            profile: NinebotTelemetrySession().linkProfile,
            permission: .readOnlyTelemetry,
            guardPolicy: NinebotCommandPolicy.telemetryOnly
        ) as? MockBLELinkSession)
        try await nbSession.connect(peripheralID: ninebotID)

        let pairingFrame = NinebotEnc2Frame(dst: 0x04, cmd: 0x5C, idx: 0x00, payload: Data(repeating: 0xAA, count: 16)).encode()
        let tftWakeFrame = NinebotTFTProjectionCommand.start(.standard).makeFrame().encode()
        let wrongSourceFrame = NinebotEnc2Frame(src: 0x01, dst: 0x04, cmd: 0x01, idx: 0xB5, payload: Data([0x02])).encode()

        for frame in [pairingFrame, tftWakeFrame, wrongSourceFrame] {
            XCTAssertThrowsError(try nbSession.write(Data([0x00, 0x01]), auditFrame: frame, to: NinebotTelemetrySession.nordicWriteUUID)) { err in
                guard case BLERadioError.commandRejected = err else {
                    XCTFail("Expected BLERadioError.commandRejected, got \(err)")
                    return
                }
            }
        }
        XCTAssertTrue(nbSession.sentWriteRequests.isEmpty)
        XCTAssertTrue(nbSession.transmittedChunks.isEmpty)
    }

    // MARK: - E2E_T2_A4_06 (F17)

    func test_E2E_T2_A4_06_LocalNetworkMonitorNoHardcodedNinebotIP() {
        // 1. Link-local 169.254.x.x, loopback 127.0.0.1, 0.0.0.0, and malformed IPs are stripped (never hardcoded fallback IP)
        let dirtyProbe = NetworkInterfaceProbeResult(
            wifiIP: "169.254.12.34",
            fallbackIP: "127.0.0.1",
            allIPv4Addresses: ["0.0.0.0", "169.254.1.1", "127.0.0.1", "not.an.ip", "999.1.1.1"]
        )
        let emptyMonitor = LocalNetworkMonitor(probe: { dirtyProbe }, initialHasCellular: false)
        let ctxEmpty = emptyMonitor.currentContext
        XCTAssertNil(ctxEmpty.wifiIP)
        XCTAssertNil(ctxEmpty.fallbackIP)
        XCTAssertTrue(ctxEmpty.allIPv4Addresses.isEmpty)
        XCTAssertNil(ctxEmpty.preferredLocalIP)
        XCTAssertFalse(ctxEmpty.allIPv4Addresses.contains("192.168.1.1"))
        XCTAssertFalse(ctxEmpty.allIPv4Addresses.contains("192.168.169.1"))

        // 2. Arbitrary subnet (10.42.0.9) is preserved verbatim without injecting vendor IPs
        let dynamicProbe = LockedBox(NetworkInterfaceProbeResult(
            wifiIP: "10.42.0.9",
            fallbackIP: nil,
            allIPv4Addresses: ["10.42.0.9"]
        ))
        let monitor = LocalNetworkMonitor(probe: { dynamicProbe.get() }, initialHasCellular: false)
        XCTAssertEqual(monitor.currentContext.wifiIP, "10.42.0.9")
        XCTAssertEqual(monitor.currentContext.preferredLocalIP, "10.42.0.9")
        XCTAssertNil(monitor.currentContext.fallbackIP)
        XCTAssertFalse(monitor.currentContext.hasCellular)

        let observedContexts = LockedBox<[LocalNetworkContext]>([])
        monitor.onChange = { ctx in
            observedContexts.withValue { $0.append(ctx) }
        }

        // Update cellular availability and probe synchronously
        let updated = monitor.updateCellularAvailability(true)
        XCTAssertTrue(updated.hasCellular)
        XCTAssertEqual(updated.preferredLocalIP, "10.42.0.9")
        XCTAssertEqual(observedContexts.get().count, 1)

        // Switching probe to no-wifi with cellular fallback updates context cleanly
        dynamicProbe.set(NetworkInterfaceProbeResult(wifiIP: nil, fallbackIP: "172.20.10.2", allIPv4Addresses: ["172.20.10.2"]))
        let cellularOnly = monitor.refreshNowSync()
        XCTAssertNil(cellularOnly.wifiIP)
        XCTAssertEqual(cellularOnly.fallbackIP, "172.20.10.2")
        XCTAssertEqual(cellularOnly.preferredLocalIP, "172.20.10.2")
        XCTAssertEqual(observedContexts.get().count, 2)
    }
}
