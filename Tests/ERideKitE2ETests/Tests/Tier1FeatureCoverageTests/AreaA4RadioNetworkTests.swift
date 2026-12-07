import Foundation
import XCTest
import ERideDomain
import ERideRadio
import E2ETestSupport

final class AreaA4RadioNetworkTests: XCTestCase {

    // MARK: - E2E_T1_A4_01 (F14, F16)

    func test_E2E_T1_A4_01_MockBrokerDiscoveryAndLeaseAcquisition() throws {
        let broker = MockBLERadioBroker()
        let discoveredEvents = LockedBox<[[BLEDiscoveredPeripheral]]>([])
        broker.onDiscoveredPeripheralsChanged = { list in
            discoveredEvents.withValue { $0.append(list) }
        }

        let controllerProfile = BLELinkProfile(
            slotID: .controller,
            pluginID: "controller.lingbo",
            serviceUUIDs: ["FFF0"],
            excludedServiceUUIDs: [BLERadioUUID.restrictedUARTServiceUUIDs.first ?? "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"],
            excludedNameKeywords: ["Ninebot"],
            notifyCharacteristicUUIDs: ["FFF1"],
            writeCharacteristicUUIDs: ["FFF2"]
        )
        let vehicleProfile = BLELinkProfile(
            slotID: .vehicleHead,
            pluginID: "vehicle.ninebot",
            serviceUUIDs: ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E"],
            notifyCharacteristicUUIDs: ["6E400003-B5A3-F393-E0A9-E50E24DCCA9E"],
            writeCharacteristicUUIDs: ["6E400002-B5A3-F393-E0A9-E50E24DCCA9E"]
        )

        let ctrlID = UUID()
        let headID = UUID()
        let excludedID = UUID()

        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: ctrlID,
            name: "LBMC_FOC",
            rssi: -52,
            advertisedServiceUUIDs: ["FFF0"]
        ))
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: headID,
            name: "Ninebot_GT",
            rssi: -48,
            advertisedServiceUUIDs: ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E"]
        ))
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: excludedID,
            name: "Ninebot_Impostor",
            rssi: -45,
            advertisedServiceUUIDs: ["FFF0", "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"]
        ))

        XCTAssertEqual(discoveredEvents.get().count, 3)

        // Filtered peripherals for .controller exclude restricted UART + Ninebot keyword
        let ctrlCandidates = broker.discoveredPeripherals(for: .controller, profile: controllerProfile)
        XCTAssertEqual(ctrlCandidates.map(\.id), [ctrlID])

        // Exclusive lease table: .controller acquires ctrlID; .vehicleHead is denied ctrlID
        XCTAssertTrue(broker.acquireLease(peripheralID: ctrlID, for: .controller))
        XCTAssertEqual(broker.leaseHolder(for: ctrlID), .controller)
        XCTAssertFalse(broker.acquireLease(peripheralID: ctrlID, for: .vehicleHead))

        // .vehicleHead acquires headID cleanly
        XCTAssertTrue(broker.acquireLease(peripheralID: headID, for: .vehicleHead))
        XCTAssertEqual(broker.leaseHolder(for: headID), .vehicleHead)

        // Releasing .controller lease allows subsequent re-lease by another slot
        broker.releaseLease(peripheralID: ctrlID, for: .controller)
        XCTAssertNil(broker.leaseHolder(for: ctrlID))
        XCTAssertTrue(broker.acquireLease(peripheralID: ctrlID, for: .batteryBMS))

        // Session open works cleanly
        let session = try broker.openSession(
            slot: .vehicleHead,
            profile: vehicleProfile,
            permission: .readOnlyTelemetry,
            guardPolicy: AllowAllGuardPolicy()
        )
        XCTAssertEqual(session.slotID, .vehicleHead)
        XCTAssertEqual(session.permission, .readOnlyTelemetry)
    }

    // MARK: - E2E_T1_A4_02 (F14, F16)

    func test_E2E_T1_A4_02_UnifiedScanServiceUUIDUnion() {
        let broker = MockBLERadioBroker()

        let ctrlProfile = BLELinkProfile(
            slotID: .controller,
            pluginID: "controller.lingbo",
            serviceUUIDs: ["FFF0", "FFE0"]
        )
        let headProfile = BLELinkProfile(
            slotID: .vehicleHead,
            pluginID: "vehicle.ninebot",
            serviceUUIDs: ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E", "FFF0"]
        )

        // 1. Register controller scan (allowDuplicates = false)
        broker.startScan(for: .controller, profile: ctrlProfile, allowDuplicates: false)
        XCTAssertEqual(broker.activeScanSlots(), [.controller])
        if case .active(let uuids, let allowDup) = broker.currentScanPlan {
            XCTAssertEqual(Set(uuids ?? []), Set(["FFF0", "FFE0"]))
            XCTAssertFalse(allowDup)
        } else {
            XCTFail("Expected active scan plan for controller")
        }

        // 2. Add vehicleHead scan (allowDuplicates = true) -> service UUIDs merged as union, allowDuplicates = true
        broker.startScan(for: .vehicleHead, profile: headProfile, allowDuplicates: true)
        XCTAssertEqual(Set(broker.activeScanSlots()), Set([.controller, .vehicleHead]))
        if case .active(let uuids, let allowDup) = broker.currentScanPlan {
            XCTAssertEqual(
                Set(uuids ?? []),
                Set(["FFF0", "FFE0", "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"])
            )
            XCTAssertEqual(uuids?.count, 3) // deduplicated union
            XCTAssertTrue(allowDup)
        } else {
            XCTFail("Expected merged active scan plan")
        }

        // 3. Stop controller scan -> vehicleHead stays active
        broker.stopScan(for: .controller)
        XCTAssertEqual(broker.activeScanSlots(), [.vehicleHead])
        if case .active(let uuids, let allowDup) = broker.currentScanPlan {
            XCTAssertEqual(Set(uuids ?? []), Set(["6E400001-B5A3-F393-E0A9-E50E24DCCA9E", "FFF0"]))
            XCTAssertTrue(allowDup)
        } else {
            XCTFail("Expected vehicleHead scan plan to remain active")
        }

        // 4. Stop last scan -> .stopped
        broker.stopScan(for: .vehicleHead)
        XCTAssertEqual(broker.currentScanPlan, .stopped)
        XCTAssertTrue(broker.activeScanSlots().isEmpty)
    }

    // MARK: - E2E_T1_A4_03 (F15, F16)

    func test_E2E_T1_A4_03_BLELinkSessionPreSubscribeAuthAndChunking() async throws {
        let broker = MockBLERadioBroker()
        let peripheralID = UUID()
        let authPayload = Data("AT+BOND=123456\r\n".utf8)
        let profile = BLELinkProfile(
            slotID: .controller,
            pluginID: "controller.lingbo",
            serviceUUIDs: ["FFF0"],
            notifyCharacteristicUUIDs: ["FFF1"],
            writeCharacteristicUUIDs: ["FFF2"],
            preSubscribeAuthWrite: BLEPreSubscribeWrite(
                serviceUUID: "FFF0",
                characteristicUUID: "FFC0",
                payload: authPayload,
                writeWithResponse: true
            )
        )

        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: "LB_Auth",
            rssi: -50,
            advertisedServiceUUIDs: ["FFF0"]
        ))
        broker.setSimulatedCharacteristics(
            [
                "FFF0": ["FFF1", "FFF2", "FFC0"]
            ],
            supportsBothWriteModes: true,
            for: peripheralID
        )

        let session = try XCTUnwrap(
            broker.openSession(
                slot: .controller,
                profile: profile,
                permission: .readOnlyTelemetry,
                guardPolicy: AllowAllGuardPolicy()
            ) as? MockBLELinkSession
        )
        session.maxWriteLength = 20

        try await session.connect(peripheralID: peripheralID)
        XCTAssertTrue(session.state.isConnected)

        // Verify pre-subscribe FFC0 auth happened BEFORE notify enable on FFF1
        let ffc0Index = session.lifecycleEvents.firstIndex(where: { $0.contains("preSubscribeWrite:") && $0.contains("FFC0") })
        let notifyIndex = session.lifecycleEvents.firstIndex(where: { $0.contains("setNotify:") && $0.contains("FFF1") })
        XCTAssertNotNil(ffc0Index)
        XCTAssertNotNil(notifyIndex)
        if let ffc0Index, let notifyIndex {
            XCTAssertLessThan(ffc0Index, notifyIndex)
        }
        XCTAssertTrue(session.sentWriteRequests.contains(where: { $0.data == authPayload }))

        // Verify outbound payload > maxWriteLength (45 bytes -> chunks <= 20 bytes: [20, 20, 5])
        let longFrame = Data((0..<45).map { UInt8($0) })
        try session.write(longFrame, auditFrame: longFrame, to: "FFF2")

        let chunkedWrites = session.transmittedChunks.filter {
            BLERadioUUID.matches($0.characteristicUUID, "FFF2")
        }
        XCTAssertEqual(chunkedWrites.count, 3)
        guard chunkedWrites.count == 3 else { return }
        XCTAssertEqual(chunkedWrites.map(\.chunk.count), [20, 20, 5])
        XCTAssertEqual(chunkedWrites.reduce(Data()) { $0 + $1.chunk }, longFrame)
        XCTAssertFalse(chunkedWrites[0].isFinalChunkOfPacket)
        XCTAssertFalse(chunkedWrites[1].isFinalChunkOfPacket)
        XCTAssertTrue(chunkedWrites[2].isFinalChunkOfPacket)

        session.disconnect()
        XCTAssertEqual(session.state, .idle)
    }

    // MARK: - E2E_T1_A4_04 (F15, F16)

    func test_E2E_T1_A4_04_BLELinkSessionTimeoutWriteModeFlip() async throws {
        let broker = MockBLERadioBroker()
        let peripheralID = UUID()
        let profile = BLELinkProfile(
            slotID: .vehicleHead,
            pluginID: "vehicle.ninebot",
            serviceUUIDs: ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E"],
            notifyCharacteristicUUIDs: ["6E400003-B5A3-F393-E0A9-E50E24DCCA9E"],
            writeCharacteristicUUIDs: ["6E400002-B5A3-F393-E0A9-E50E24DCCA9E"],
            silentWriteFlipTimeoutSeconds: 2.5
        )
        let writeUUID = "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"

        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: "NB_Head",
            rssi: -55,
            advertisedServiceUUIDs: ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E"]
        ))
        broker.setSimulatedCharacteristics(
            ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E": [writeUUID, "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"]],
            supportsBothWriteModes: true,
            for: peripheralID
        )

        let session = try XCTUnwrap(
            broker.openSession(
                slot: .vehicleHead,
                profile: profile,
                permission: .readOnlyTelemetry,
                guardPolicy: AllowAllGuardPolicy()
            ) as? MockBLELinkSession
        )
        session.autoPumpWrites = false
        try await session.connect(peripheralID: peripheralID)
        XCTAssertEqual(session.currentWriteMode(for: writeUUID), .withoutResponse)

        // Send silent write at t=10.0 without any inbound notify response
        try session.write(Data([0x5A, 0x01, 0x02]), auditFrame: nil, to: writeUUID)
        session.pumpWrites(at: 10.0)

        // Before 2.5s timeout -> still .withoutResponse
        XCTAssertNil(session.evaluateSilentWriteTimeout(for: writeUUID, at: 12.0))
        XCTAssertEqual(session.currentWriteMode(for: writeUUID), .withoutResponse)

        // After 2.5s without response -> flips to .withResponse
        let flipped = session.evaluateSilentWriteTimeout(for: writeUUID, at: 12.6)
        XCTAssertEqual(flipped, .withResponse)
        XCTAssertEqual(session.currentWriteMode(for: writeUUID), .withResponse)

        // Next write uses .withResponse and waits for completion before second write drains
        session.autoPumpWrites = true
        try session.write(Data([0x5A, 0x03, 0x04]), auditFrame: nil, to: writeUUID)
        try session.write(Data([0x5A, 0x05, 0x06]), auditFrame: nil, to: writeUUID)
        XCTAssertEqual(session.transmittedChunks.last?.mode, .withResponse)
        XCTAssertEqual(session.queuedPacketCount(), 1)
        session.completeWriteWithResponse()
        XCTAssertEqual(session.queuedPacketCount(), 0)
    }

    // MARK: - E2E_T1_A4_05 (F17)

    func test_E2E_T1_A4_05_LocalNetworkMonitorVendorNeutralContext() {
        let probeState = LockedBox<NetworkInterfaceProbeResult>(
            NetworkInterfaceProbeResult(
                wifiIP: "192.168.4.12",
                fallbackIP: "172.20.10.2",
                allIPv4Addresses: ["192.168.4.12", "172.20.10.2"]
            )
        )
        let monitor = LocalNetworkMonitor(
            probe: { probeState.get() },
            initialHasCellular: false
        )

        let observed = LockedBox<[LocalNetworkContext]>([])
        monitor.onChange = { ctx in
            observed.withValue { $0.append(ctx) }
        }

        let initial = monitor.refreshNowSync()
        XCTAssertEqual(initial.wifiIP, "192.168.4.12")
        XCTAssertEqual(initial.preferredLocalIP, "192.168.4.12")
        XCTAssertEqual(initial.allIPv4Addresses, ["192.168.4.12", "172.20.10.2"])
        XCTAssertFalse(initial.hasCellular)

        // Update cellular availability and drop Wi-Fi -> falls back to fallbackIP (1st change)
        probeState.set(NetworkInterfaceProbeResult(wifiIP: nil, fallbackIP: "172.20.10.2", allIPv4Addresses: ["172.20.10.2"]))
        let cellularCtx = monitor.updateCellularAvailability(true)
        XCTAssertNil(cellularCtx.wifiIP)
        XCTAssertEqual(cellularCtx.fallbackIP, "172.20.10.2")
        XCTAssertEqual(cellularCtx.preferredLocalIP, "172.20.10.2")
        XCTAssertTrue(cellularCtx.hasCellular)

        // Restore Wi-Fi -> 2nd change observed
        probeState.set(NetworkInterfaceProbeResult(wifiIP: "192.168.1.50", fallbackIP: "172.20.10.2", allIPv4Addresses: ["192.168.1.50", "172.20.10.2"]))
        let restored = monitor.refreshNowSync()
        XCTAssertEqual(restored.wifiIP, "192.168.1.50")

        XCTAssertGreaterThanOrEqual(observed.get().count, 2)
    }
}

private struct AllowAllGuardPolicy: CommandGuardPolicy {
    let policyID = "e2e.allow_all"
    func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        .allowed
    }
}
