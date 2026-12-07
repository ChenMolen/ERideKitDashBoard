import Combine
import CoreBluetooth
import ERideDomain
@testable import ERideRadio
import XCTest

private final class TestCollector<Element>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Element] = []

    var values: [Element] {
        lock.lock()
        defer { lock.unlock() }
        return storage
    }

    func append(_ element: Element) {
        lock.lock()
        storage.append(element)
        lock.unlock()
    }
}

private struct AuditFramePolicy: CommandGuardPolicy {
    let policyID = "test.audit_frame_policy"
    let allowedHeaderByte: UInt8

    func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard permission >= .whitelistedDisplayControl else {
            return .rejected(reason: "Read-only permission forbids writes")
        }
        guard let first = Array(frame).first, first == allowedHeaderByte else {
            return .rejected(reason: "Unauthorized frame header")
        }
        return .allowed
    }
}

final class BLERadioBrokerTests: XCTestCase {
    private let nusPrimary = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    private let nusSecondary = "6E400001-0000-0000-006E-696E65626F74"

    private func makeControllerProfile(
        excludedServices: [String] = [],
        excludedKeywords: [String] = [],
        preAuth: BLEPreSubscribeWrite? = nil,
        settleDelay: TimeInterval = 0
    ) -> BLELinkProfile {
        BLELinkProfile(
            slotID: .controller,
            pluginID: "plugin.controller.test",
            serviceUUIDs: ["FFF0"],
            excludedServiceUUIDs: excludedServices,
            excludedNameKeywords: excludedKeywords,
            notifyCharacteristicUUIDs: ["FFF1"],
            writeCharacteristicUUIDs: ["FFF2"],
            readCharacteristicUUIDs: ["2A00"],
            preSubscribeAuthWrite: preAuth,
            gattSettleDelaySeconds: settleDelay,
            silentWriteFlipTimeoutSeconds: 2.5
        )
    }

    private func makeVehicleHeadProfile() -> BLELinkProfile {
        BLELinkProfile(
            slotID: .vehicleHead,
            pluginID: "plugin.head.test",
            serviceUUIDs: [nusPrimary],
            notifyCharacteristicUUIDs: ["6E400003-B5A3-F393-E0A9-E50E24DCCA9E"],
            writeCharacteristicUUIDs: ["6E400002-B5A3-F393-E0A9-E50E24DCCA9E"]
        )
    }

    private func makeBMSProfile() -> BLELinkProfile {
        BLELinkProfile(
            slotID: .batteryBMS,
            pluginID: "plugin.bms.test",
            serviceUUIDs: ["FFF0"],
            notifyCharacteristicUUIDs: ["FFF1"],
            writeCharacteristicUUIDs: ["FFF2"]
        )
    }

    func testExclusiveFFF0LeaseContentionAndIdempotency() async throws {
        let broker = MockBLERadioBroker()
        let peripheralID = UUID()
        let sharedFFF0 = BLEDiscoveredPeripheral(
            id: peripheralID,
            name: "DriveUnit-FFF0",
            rssi: -52,
            advertisedServiceUUIDs: ["FFF0"]
        )
        broker.simulateDiscover(sharedFFF0)

        // Controller acquires lease; repeat acquisition by same slot is idempotent
        XCTAssertTrue(broker.acquireLease(peripheralID: peripheralID, for: .controller))
        XCTAssertTrue(broker.acquireLease(peripheralID: peripheralID, for: .controller))
        XCTAssertEqual(broker.leaseHolder(for: peripheralID), .controller)

        // BMS cannot hijack or release controller's FFF0 lease
        XCTAssertFalse(broker.acquireLease(peripheralID: peripheralID, for: .batteryBMS))
        broker.releaseLease(peripheralID: peripheralID, for: .batteryBMS)
        XCTAssertEqual(broker.leaseHolder(for: peripheralID), .controller)

        // Filtered scan list for BMS excludes peripheral leased by controller
        let bmsCandidates = broker.discoveredPeripherals(for: .batteryBMS, profile: makeBMSProfile())
        XCTAssertTrue(bmsCandidates.isEmpty)

        // Connecting BMS session fails with leaseDenied
        let bmsSession = try broker.openSession(
            slot: .batteryBMS,
            profile: makeBMSProfile(),
            permission: .readOnlyTelemetry,
            guardPolicy: DenyAllCommandGuardPolicy()
        )
        do {
            try await bmsSession.connect(peripheralID: peripheralID)
            XCTFail("Expected leaseDenied error")
        } catch let error as BLERadioError {
            XCTAssertEqual(error, .leaseDenied(peripheralID: peripheralID, heldBy: .controller))
        }

        // Release controller lease -> BMS can now acquire and connect
        broker.releaseLease(peripheralID: peripheralID, for: .controller)
        XCTAssertNil(broker.leaseHolder(for: peripheralID))
        try await bmsSession.connect(peripheralID: peripheralID)
        XCTAssertEqual(broker.leaseHolder(for: peripheralID), .batteryBMS)
        XCTAssertTrue(bmsSession.state.isConnected)
    }

    func testNUSIsolationOnControllerAndBMSAdvertisementAndPostConnect() async throws {
        let broker = MockBLERadioBroker()
        let headPrimaryID = UUID()
        let headSecondaryID = UUID()
        let hiddenNUSControllerID = UUID()
        let cleanControllerID = UUID()

        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: headPrimaryID,
            name: "VehicleHead-A",
            rssi: -45,
            advertisedServiceUUIDs: [nusPrimary, "FFF0"]
        ))
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: headSecondaryID,
            name: "VehicleHead-B",
            rssi: -48,
            advertisedServiceUUIDs: [nusSecondary]
        ))
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: hiddenNUSControllerID,
            name: "MaskedUnit",
            rssi: -50,
            advertisedServiceUUIDs: ["FFF0"]
        ))
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: cleanControllerID,
            name: "ExcludedKeyword-Demo",
            rssi: -55,
            advertisedServiceUUIDs: ["FFF0"]
        ))

        // Vehicle head is allowed to see and lease NUS peripherals
        let headVisible = broker.discoveredPeripherals(for: .vehicleHead, profile: makeVehicleHeadProfile())
        XCTAssertTrue(headVisible.contains(where: { $0.id == headPrimaryID }))
        XCTAssertTrue(broker.acquireLease(peripheralID: headPrimaryID, for: .vehicleHead))
        broker.releaseLease(peripheralID: headPrimaryID, for: .vehicleHead)

        // Controller & BMS block NUS at discovery and lease level
        let controllerProfile = makeControllerProfile(excludedKeywords: ["excludedkeyword"])
        let controllerVisible = broker.discoveredPeripherals(for: .controller, profile: controllerProfile)
        XCTAssertEqual(controllerVisible.map(\.id), [hiddenNUSControllerID])

        XCTAssertFalse(broker.acquireLease(peripheralID: headPrimaryID, for: .controller))
        XCTAssertFalse(broker.acquireLease(peripheralID: headSecondaryID, for: .batteryBMS))

        let bmsSession = try broker.openSession(
            slot: .batteryBMS,
            profile: makeBMSProfile(),
            permission: .readOnlyTelemetry,
            guardPolicy: DenyAllCommandGuardPolicy()
        )
        do {
            try await bmsSession.connect(peripheralID: headPrimaryID)
            XCTFail("Expected excludedPeripheral error for NUS on BMS")
        } catch let error as BLERadioError {
            if case .excludedPeripheral = error {
                // Expected
            } else {
                XCTFail("Unexpected error: \(error)")
            }
        }

        // Post-connect discovery guard: peripheral hides NUS in advertisement, exposes it in GATT services
        broker.setDiscoveredServices(["FFF0", nusPrimary], for: hiddenNUSControllerID)
        let controllerSession = try broker.openSession(
            slot: .controller,
            profile: controllerProfile,
            permission: .whitelistedDisplayControl,
            guardPolicy: AuditFramePolicy(allowedHeaderByte: 0xA5)
        )
        do {
            try await controllerSession.connect(peripheralID: hiddenNUSControllerID)
            XCTFail("Expected post-connect NUS rejection")
        } catch let error as BLERadioError {
            if case .excludedPeripheral = error {
                // Expected; lease must also be released
                XCTAssertNil(broker.leaseHolder(for: hiddenNUSControllerID))
            } else {
                XCTFail("Unexpected error: \(error)")
            }
        }

        // Excluded keyword blocks connect cleanly
        do {
            try await controllerSession.connect(peripheralID: cleanControllerID)
            XCTFail("Expected keyword exclusion")
        } catch let error as BLERadioError {
            if case .excludedPeripheral = error {
                // Expected
            } else {
                XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testUnifiedScanServiceUUIDUnionAndNonClobberingStopScan() {
        let broker = MockBLERadioBroker()

        broker.startScan(for: .vehicleHead, profile: makeVehicleHeadProfile(), allowDuplicates: false)
        XCTAssertEqual(
            broker.currentScanPlan,
            .active(serviceUUIDs: [nusPrimary], allowDuplicates: false)
        )

        broker.startScan(for: .controller, profile: makeControllerProfile(), allowDuplicates: true)
        XCTAssertEqual(
            broker.currentScanPlan,
            .active(serviceUUIDs: [nusPrimary, "FFF0"], allowDuplicates: true)
        )

        // Stopping vehicleHead must NOT clobber controller scan
        broker.stopScan(for: .vehicleHead)
        XCTAssertEqual(broker.activeScanSlots(), [.controller])
        XCTAssertEqual(
            broker.currentScanPlan,
            .active(serviceUUIDs: ["FFF0"], allowDuplicates: true)
        )

        // Adding unfiltered scan collapses serviceUUIDs to nil
        let unfilteredBMS = BLELinkProfile(
            slotID: .batteryBMS,
            pluginID: "plugin.bms.unfiltered",
            serviceUUIDs: ["FFE0"],
            requiresUnfilteredForegroundScan: true
        )
        broker.startScan(for: .batteryBMS, profile: unfilteredBMS, allowDuplicates: false)
        XCTAssertEqual(
            broker.currentScanPlan,
            .active(serviceUUIDs: nil, allowDuplicates: true)
        )

        broker.stopScan(for: .controller)
        broker.stopScan(for: .batteryBMS)
        XCTAssertEqual(broker.currentScanPlan, .stopped)
    }

    func testPreSubscribeAuthWriteExecutedStrictlyBeforeNotifySubscription() async throws {
        let broker = MockBLERadioBroker()
        let controllerID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: controllerID,
            name: "DriveCtrl-Bonded",
            rssi: -42,
            advertisedServiceUUIDs: ["FFF0"]
        ))

        let authPayload = Data("AT+BOND=123456\r\n".utf8)
        let profile = makeControllerProfile(
            preAuth: BLEPreSubscribeWrite(
                serviceUUID: "FFF0",
                characteristicUUID: "FFC0",
                payload: authPayload,
                writeWithResponse: true
            ),
            settleDelay: 0.01
        )

        let session = try broker.openSession(
            slot: .controller,
            profile: profile,
            permission: .whitelistedDisplayControl,
            guardPolicy: AuditFramePolicy(allowedHeaderByte: 0x01)
        )
        guard let mockSession = session as? MockBLELinkSession else {
            return XCTFail("Expected MockBLELinkSession")
        }

        try await mockSession.connect(peripheralID: controllerID)

        guard let preAuthIdx = mockSession.lifecycleEvents.firstIndex(of: "preSubscribeWrite:FFC0"),
              let notifyIdx = mockSession.lifecycleEvents.firstIndex(of: "setNotify:FFF1:true"),
              let settleIdx = mockSession.lifecycleEvents.firstIndex(where: { $0.hasPrefix("settleDelay:") }),
              let connectedIdx = mockSession.lifecycleEvents.firstIndex(of: "connected") else {
            return XCTFail("Missing expected lifecycle events: \(mockSession.lifecycleEvents)")
        }

        XCTAssertLessThan(preAuthIdx, notifyIdx)
        XCTAssertLessThan(notifyIdx, settleIdx)
        XCTAssertLessThan(settleIdx, connectedIdx)
    }

    func testCommandGuardPolicyEvaluatesAuditFrameBeforeQueueOrTransmit() async throws {
        let broker = MockBLERadioBroker()
        let peripheralID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: "GuardedHead",
            rssi: -40,
            advertisedServiceUUIDs: ["FFF0"]
        ))

        // 1. DenyAllCommandGuardPolicy rejects before queuing
        let denySession = try broker.openSession(
            slot: .controller,
            profile: makeControllerProfile(),
            permission: .explicitUserPairing,
            guardPolicy: DenyAllCommandGuardPolicy()
        )
        try await denySession.connect(peripheralID: peripheralID)

        let failureMessages = TestCollector<String>()
        denySession.onWriteFailure = { charUUID, message in
            failureMessages.append("\(charUUID):\(message)")
        }

        XCTAssertThrowsError(try denySession.write(Data([0xA5, 0x01]), to: "FFF2")) { error in
            XCTAssertEqual(error as? BLERadioError, .commandRejected(reason: "Outbound writes are disabled for this slot"))
        }
        XCTAssertEqual(failureMessages.values.count, 1)
        XCTAssertTrue((denySession as? MockBLELinkSession)?.sentWriteRequests.isEmpty ?? false)
        denySession.disconnect()

        // 2. AuditFramePolicy inspects `auditFrame` when provided (ciphertext vs plaintext)
        let auditSession = try broker.openSession(
            slot: .controller,
            profile: makeControllerProfile(),
            permission: .whitelistedDisplayControl,
            guardPolicy: AuditFramePolicy(allowedHeaderByte: 0x5A)
        )
        try await auditSession.connect(peripheralID: peripheralID)

        // Ciphertext starts with 0x5A, but plaintext auditFrame starts with 0xFF -> MUST reject
        let fakeCipher = Data([0x5A, 0x99, 0x88])
        let forbiddenPlaintext = Data([0xFF, 0x01])
        XCTAssertThrowsError(try auditSession.write(fakeCipher, auditFrame: forbiddenPlaintext, to: "FFF2")) { error in
            XCTAssertEqual(error as? BLERadioError, .commandRejected(reason: "Unauthorized frame header"))
        }

        // Ciphertext starts with 0x11, plaintext auditFrame starts with 0x5A -> MUST allow
        let realCipher = Data([0x11, 0x22, 0x33])
        let allowedPlaintext = Data([0x5A, 0x02])
        try auditSession.write(realCipher, auditFrame: allowedPlaintext, to: "FFF2")
        let mockAudit = try XCTUnwrap(auditSession as? MockBLELinkSession)
        XCTAssertEqual(mockAudit.transmittedChunks.count, 1)
        XCTAssertEqual(mockAudit.transmittedChunks.first?.chunk, realCipher)
    }

    func testStaleAttemptTokenIgnoresLateCallbacksAndDisconnects() async throws {
        let broker = MockBLERadioBroker()
        let peripheralID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: "SessionTarget",
            rssi: -41,
            advertisedServiceUUIDs: ["FFF0"]
        ))

        let session = try broker.openSession(
            slot: .controller,
            profile: makeControllerProfile(),
            permission: .whitelistedDisplayControl,
            guardPolicy: AuditFramePolicy(allowedHeaderByte: 0x01)
        )
        let mock = try XCTUnwrap(session as? MockBLELinkSession)

        let receivedValues = TestCollector<Data>()
        mock.onValueReceived = { _, data in
            receivedValues.append(data)
        }

        try await mock.connect(peripheralID: peripheralID)
        let token1 = mock.activeAttemptToken
        mock.disconnect()

        try await mock.connect(peripheralID: peripheralID)
        let token2 = mock.activeAttemptToken
        XCTAssertNotEqual(token1, token2)
        XCTAssertTrue(mock.state.isConnected)

        // Stale token1 events must all be ignored
        XCTAssertFalse(mock.simulateIncomingValue(characteristicUUID: "FFF1", data: Data([0xDE, 0xAD]), attemptToken: token1))
        XCTAssertNil(mock.evaluateSilentWriteTimeout(for: "FFF2", at: 100.0, attemptToken: token1))
        XCTAssertFalse(mock.simulateUnexpectedDisconnect(reason: "Stale link drop", attemptToken: token1))
        XCTAssertTrue(mock.state.isConnected)
        XCTAssertTrue(receivedValues.values.isEmpty)

        // Current token2 event succeeds
        XCTAssertTrue(mock.simulateIncomingValue(characteristicUUID: "FFF1", data: Data([0xCA, 0xFE]), attemptToken: token2))
        XCTAssertEqual(receivedValues.values, [Data([0xCA, 0xFE])])
    }

    func testSystemConnectedRetrievalAndPublishersAndSafeUUIDParsing() async {
        let broker = MockBLERadioBroker()
        let sysID = UUID()
        broker.setSystemConnectedPeripherals([
            BLEDiscoveredPeripheral(
                id: sysID,
                name: "SystemPairedHead",
                rssi: 0,
                advertisedServiceUUIDs: [nusPrimary]
            )
        ])

        let retrieved = broker.retrieveSystemConnectedPeripherals(serviceUUIDs: [nusPrimary])
        XCTAssertEqual(retrieved.count, 1)
        XCTAssertEqual(retrieved.first?.id, sysID)
        XCTAssertEqual(retrieved.first?.isSystemConnected, true)
        XCTAssertNil(broker.leaseHolder(for: sysID))

        // Verify Combine publisher + AsyncStream emit discoveries
        var combineSnapshots: [[BLEDiscoveredPeripheral]] = []
        let cancellable = broker.discoveredPeripheralsPublisher.sink { combineSnapshots.append($0) }
        defer { cancellable.cancel() }

        let extraID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: extraID,
            name: "NearbyCtrl",
            rssi: -60,
            advertisedServiceUUIDs: ["FFF0"]
        ))
        XCTAssertTrue(combineSnapshots.last?.contains(where: { $0.id == extraID }) ?? false)

        var iterator = broker.discoveredPeripheralsStream().makeAsyncIterator()
        let streamSnapshot = await iterator.next()
        XCTAssertTrue(streamSnapshot?.contains(where: { $0.id == extraID }) ?? false)

        // Safe CBUUID validation never traps on malformed strings
        XCTAssertNil(BLERadioUUID.parseCBUUID(""))
        XCTAssertNil(BLERadioUUID.parseCBUUID("NOT-A-VALID-UUID"))
        XCTAssertNil(BLERadioUUID.parseCBUUID("ZZZZ"))
        XCTAssertEqual(BLERadioUUID.normalize("fff0"), "FFF0")
        XCTAssertTrue(BLERadioUUID.matches("FFF0", "0000FFF0-0000-1000-8000-00805F9B34FB"))

        // Platform options check (non-crash on macOS / iOS)
        let options = BLERadioBroker.makeCentralOptions(restoreIdentifier: "com.eridekit.restore")
        #if os(iOS)
        XCTAssertEqual(options[CBCentralManagerOptionShowPowerAlertKey] as? Bool, true)
        XCTAssertNil(options[CBCentralManagerOptionRestoreIdentifierKey])
        #else
        XCTAssertTrue(options.isEmpty)
        #endif
    }

    func testMockDisconnectAndTaskCancelDuringGATTSettleReleaseLeaseAndResetIdle() async throws {
        let broker = MockBLERadioBroker()
        let p1 = UUID()
        let p2 = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: p1,
            name: "SlowSettle-1",
            rssi: -40,
            advertisedServiceUUIDs: ["FFF0"]
        ))
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: p2,
            name: "SlowSettle-2",
            rssi: -42,
            advertisedServiceUUIDs: ["FFF0"]
        ))

        let profile = makeControllerProfile(settleDelay: 0.35)
        let session = try XCTUnwrap(
            try broker.openSession(
                slot: .controller,
                profile: profile,
                permission: .whitelistedDisplayControl,
                guardPolicy: AuditFramePolicy(allowedHeaderByte: 0x01)
            ) as? MockBLELinkSession
        )

        // 1. disconnect() called mid-gattSettleDelaySeconds
        let connectTask1 = Task {
            try await session.connect(peripheralID: p1)
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(broker.leaseHolder(for: p1), .controller)
        session.disconnect()

        do {
            try await connectTask1.value
            XCTFail("Expected connect to fail after disconnect")
        } catch let error as BLERadioError {
            XCTAssertEqual(error, .cancelled)
        }
        XCTAssertNil(broker.leaseHolder(for: p1))
        XCTAssertEqual(session.state, .idle)

        // 2. Task.cancel() called mid-gattSettleDelaySeconds
        let connectTask2 = Task {
            try await session.connect(peripheralID: p2)
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(broker.leaseHolder(for: p2), .controller)
        connectTask2.cancel()

        do {
            try await connectTask2.value
            XCTFail("Expected connect to throw BLERadioError.cancelled on Task.cancel()")
        } catch let error as BLERadioError {
            XCTAssertEqual(error, .cancelled)
        }
        XCTAssertNil(broker.leaseHolder(for: p2))
        XCTAssertEqual(session.state, .idle)
    }

    func testMockTargetSwitchConnectP1ToP2ReleasesP1Lease() async throws {
        let broker = MockBLERadioBroker()
        let p1 = UUID()
        let p2 = UUID()
        let p3 = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: p1, name: "Unit-1", rssi: -40, advertisedServiceUUIDs: ["FFF0"]))
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: p2, name: "Unit-2", rssi: -41, advertisedServiceUUIDs: ["FFF0"]))
        broker.simulateDiscover(BLEDiscoveredPeripheral(id: p3, name: "Unit-3", rssi: -42, advertisedServiceUUIDs: ["FFF0"]))

        let session = try XCTUnwrap(
            try broker.openSession(
                slot: .controller,
                profile: makeControllerProfile(),
                permission: .whitelistedDisplayControl,
                guardPolicy: AuditFramePolicy(allowedHeaderByte: 0x01)
            ) as? MockBLELinkSession
        )

        try await session.connect(peripheralID: p1)
        XCTAssertEqual(broker.leaseHolder(for: p1), .controller)

        // Switch directly to p2 without calling disconnect()
        try await session.connect(peripheralID: p2)
        XCTAssertNil(broker.leaseHolder(for: p1))
        XCTAssertEqual(broker.leaseHolder(for: p2), .controller)
        XCTAssertEqual(session.connectedPeripheralID, p2)

        // Sibling slot can now acquire p1
        XCTAssertTrue(broker.acquireLease(peripheralID: p1, for: .batteryBMS))
        XCTAssertEqual(broker.leaseHolder(for: p1), .batteryBMS)

        // Switching to p3 when p3 is leased by BMS still releases p2 and fails cleanly
        XCTAssertTrue(broker.acquireLease(peripheralID: p3, for: .batteryBMS))
        do {
            try await session.connect(peripheralID: p3)
            XCTFail("Expected leaseDenied for p3")
        } catch let error as BLERadioError {
            XCTAssertEqual(error, .leaseDenied(peripheralID: p3, heldBy: .batteryBMS))
        }
        XCTAssertNil(broker.leaseHolder(for: p2))
    }

    func testBLERadioBrokerSessionReplacementAndTargetSwitchPreserveActiveLease() async throws {
        let broker = BLERadioBroker()
        let p1 = UUID()
        let p2 = UUID()

        let session1 = try XCTUnwrap(
            try broker.openSession(
                slot: .controller,
                profile: makeControllerProfile(),
                permission: .whitelistedDisplayControl,
                guardPolicy: AuditFramePolicy(allowedHeaderByte: 0x01)
            ) as? BLELinkSession
        )

        // Acquire lease and start attempt for session1 on p1
        XCTAssertTrue(broker.acquireLease(peripheralID: p1, for: .controller, sessionID: session1.sessionID))
        _ = session1.beginNewAttempt(peripheralID: p1, peripheralName: "P1")
        XCTAssertEqual(broker.leaseHolder(for: p1), .controller)

        // Rapid disconnect() synchronously releases lease, and immediate re-acquire on same session survives bleQueue teardown
        session1.disconnect()
        XCTAssertNil(broker.leaseHolder(for: p1))
        XCTAssertTrue(broker.acquireLease(peripheralID: p1, for: .controller, sessionID: session1.sessionID))
        _ = session1.beginNewAttempt(peripheralID: p1, peripheralName: "P1")

        let drainExp1 = expectation(description: "Drain bleQueue after disconnect")
        broker.enqueueBarrierForTesting { drainExp1.fulfill() }
        await fulfillment(of: [drainExp1], timeout: 2.0)
        XCTAssertEqual(broker.leaseHolder(for: p1), .controller)

        // Replace session1 with session2 via openSession (which calls session1.disconnect()), then immediately lease p1 for session2
        let session2 = try XCTUnwrap(
            try broker.openSession(
                slot: .controller,
                profile: makeControllerProfile(),
                permission: .whitelistedDisplayControl,
                guardPolicy: AuditFramePolicy(allowedHeaderByte: 0x01)
            ) as? BLELinkSession
        )
        XCTAssertNil(broker.leaseHolder(for: p1))
        XCTAssertTrue(broker.acquireLease(peripheralID: p1, for: .controller, sessionID: session2.sessionID))
        _ = session2.beginNewAttempt(peripheralID: p1, peripheralName: "P1")

        // Late releaseLease / acquireLease from evicted session1 must NOT touch session2's lease
        broker.releaseLease(peripheralID: p1, for: .controller, sessionID: session1.sessionID)
        XCTAssertFalse(broker.acquireLease(peripheralID: p1, for: .controller, sessionID: session1.sessionID))
        XCTAssertEqual(broker.leaseHolder(for: p1), .controller)

        let drainExp2 = expectation(description: "Drain bleQueue after openSession replacement")
        broker.enqueueBarrierForTesting { drainExp2.fulfill() }
        await fulfillment(of: [drainExp2], timeout: 2.0)
        XCTAssertEqual(broker.leaseHolder(for: p1), .controller)
        XCTAssertEqual(session2.state, .connecting(peripheralName: "P1", peripheralID: p1))

        // Target switch on session2 from p1 -> p2 cleans up p1's lease synchronously
        session2.cleanupPriorAttemptForTargetSwitch(newPeripheralID: p2, broker: broker)
        XCTAssertNil(broker.leaseHolder(for: p1))
        XCTAssertTrue(broker.acquireLease(peripheralID: p2, for: .controller, sessionID: session2.sessionID))
        _ = session2.beginNewAttempt(peripheralID: p2, peripheralName: "P2")

        let drainExp3 = expectation(description: "Drain bleQueue after target switch")
        broker.enqueueBarrierForTesting { drainExp3.fulfill() }
        await fulfillment(of: [drainExp3], timeout: 2.0)
        XCTAssertNil(broker.leaseHolder(for: p1))
        XCTAssertEqual(broker.leaseHolder(for: p2), .controller)

        session2.disconnect()
        XCTAssertNil(broker.leaseHolder(for: p2))

        // Also verify MockBLERadioBroker openSession replacement + connect(sameID)
        let mockBroker = MockBLERadioBroker()
        mockBroker.simulateDiscover(BLEDiscoveredPeripheral(id: p1, name: "Mock-1", rssi: -40, advertisedServiceUUIDs: ["FFF0"]))
        let mockS1 = try mockBroker.openSession(
            slot: .controller,
            profile: makeControllerProfile(),
            permission: .whitelistedDisplayControl,
            guardPolicy: AuditFramePolicy(allowedHeaderByte: 0x01)
        )
        try await mockS1.connect(peripheralID: p1)
        let mockS2 = try mockBroker.openSession(
            slot: .controller,
            profile: makeControllerProfile(),
            permission: .whitelistedDisplayControl,
            guardPolicy: AuditFramePolicy(allowedHeaderByte: 0x01)
        )
        XCTAssertNil(mockBroker.leaseHolder(for: p1))
        try await mockS2.connect(peripheralID: p1)
        XCTAssertEqual(mockBroker.leaseHolder(for: p1), .controller)
        XCTAssertTrue(mockS2.state.isConnected)
    }

    func testMockSessionThreadSafeGettersUnderConcurrentWritesAndReads() async throws {
        let broker = MockBLERadioBroker()
        let peripheralID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: "ConcurrentMock",
            rssi: -40,
            advertisedServiceUUIDs: ["FFF0"]
        ))
        let session = try XCTUnwrap(
            try broker.openSession(
                slot: .controller,
                profile: makeControllerProfile(),
                permission: .whitelistedDisplayControl,
                guardPolicy: AuditFramePolicy(allowedHeaderByte: 0x5A)
            ) as? MockBLELinkSession
        )
        try await session.connect(peripheralID: peripheralID)

        await withTaskGroup(of: Void.self) { group in
            for idx in 0..<4 {
                group.addTask {
                    for iter in 0..<25 {
                        let byte = UInt8((idx * 25 + iter) & 0xFF)
                        try? session.write(Data([0x5A, byte]), to: "FFF2")
                        _ = session.sentWriteRequests
                        _ = session.transmittedChunks
                        _ = session.lifecycleEvents
                        _ = session.connectCount
                        _ = session.disconnectCount
                    }
                }
            }
        }
        XCTAssertEqual(session.sentWriteRequests.count, 100)
        XCTAssertEqual(session.transmittedChunks.count, 100)
    }

    func testInvalidateSessionClearsSlotAndPreCancelledConnectThrowsCancelled() async throws {
        let broker = MockBLERadioBroker()
        let p1 = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: p1,
            name: "RaceTarget",
            rssi: -45,
            advertisedServiceUUIDs: ["FFF0"]
        ))

        let session1 = try broker.openSession(
            slot: .controller,
            profile: makeControllerProfile(),
            permission: .readOnlyTelemetry,
            guardPolicy: DenyAllCommandGuardPolicy()
        )
        broker.invalidateSession(session1, for: .controller)
        XCTAssertNil(broker.session(for: .controller))

        do {
            try await session1.connect(peripheralID: p1)
            XCTFail("Invalidated session must reject subsequent connect")
        } catch let error as BLERadioError {
            XCTAssertEqual(error, .cancelled)
        }
        XCTAssertNil(broker.leaseHolder(for: p1))

        let session2 = try broker.openSession(
            slot: .controller,
            profile: makeControllerProfile(),
            permission: .readOnlyTelemetry,
            guardPolicy: DenyAllCommandGuardPolicy()
        )
        let preCancelledTask = Task {
            try await session2.connect(peripheralID: p1)
        }
        preCancelledTask.cancel()
        do {
            try await preCancelledTask.value
            XCTFail("Cancelled task must reject connect before acquiring lease")
        } catch let error as BLERadioError {
            XCTAssertEqual(error, .cancelled)
        }
        XCTAssertNil(broker.leaseHolder(for: p1))
        XCTAssertNotEqual(session2.state.isConnected, true)
    }

    func testConcurrentInvalidateSessionVsConnect100IterationsNeverLeaksLeaseOrConnects() async throws {
        // 1. Direct BLERadioBroker & BLELinkSession guard after invalidateSession
        let realBroker = BLERadioBroker()
        let realPID = UUID()
        let realSession = try XCTUnwrap(
            try realBroker.openSession(
                slot: .controller,
                profile: makeControllerProfile(),
                permission: .readOnlyTelemetry,
                guardPolicy: DenyAllCommandGuardPolicy()
            ) as? BLELinkSession
        )
        realBroker.invalidateSession(realSession, for: .controller)
        XCTAssertFalse(
            realBroker.acquireLease(peripheralID: realPID, for: .controller, sessionID: realSession.sessionID),
            "acquireLease must reject invalidated session even when slot is nil"
        )
        XCTAssertNil(realSession.beginNewAttempt(peripheralID: realPID, peripheralName: "Invalidated"))
        XCTAssertNil(realBroker.leaseHolder(for: realPID))

        // 2. 100-iteration concurrency race on MockBLERadioBroker: invalidateSession vs connect
        for iter in 0..<100 {
            let broker = MockBLERadioBroker()
            let pid = UUID()
            broker.simulateDiscover(BLEDiscoveredPeripheral(
                id: pid,
                name: "RaceUnit-\(iter)",
                rssi: -45,
                advertisedServiceUUIDs: ["FFF0"]
            ))
            let profile = makeControllerProfile(settleDelay: iter % 2 == 0 ? 0 : 0.005)
            let session = try XCTUnwrap(
                try broker.openSession(
                    slot: .controller,
                    profile: profile,
                    permission: .readOnlyTelemetry,
                    guardPolicy: DenyAllCommandGuardPolicy()
                ) as? MockBLELinkSession
            )

            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    if iter % 3 == 1 {
                        await Task.yield()
                    }
                    try? await session.connect(peripheralID: pid)
                }
                group.addTask {
                    if iter % 3 == 2 {
                        await Task.yield()
                    }
                    broker.invalidateSession(session, for: .controller)
                }
            }

            XCTAssertNil(
                broker.leaseHolder(for: pid),
                "Iteration \(iter): invalidated session leaked lease for \(pid)"
            )
            XCTAssertFalse(
                session.state.isConnected,
                "Iteration \(iter): invalidated session ended in connected state"
            )
            XCTAssertNil(broker.session(for: .controller))
        }
    }

    func testScanPlanTrackerDeduplicatesIdenticalPlansAndResetsOnPowerOff() {
        var tracker = BLEScanPlanTracker()

        // Initial .stopped requires no redundant stopScan call
        XCTAssertEqual(tracker.transition(to: .stopped), .noChange)

        // First active plan starts scan; identical repeat is deduplicated
        let planA = BLEScanPlan.active(serviceUUIDs: ["FFF0"], allowDuplicates: false)
        XCTAssertEqual(
            tracker.transition(to: planA),
            .startScan(serviceUUIDs: ["FFF0"], allowDuplicates: false)
        )
        XCTAssertEqual(tracker.transition(to: planA), .noChange)

        // Changing allowDuplicates applies new scan plan
        let planB = BLEScanPlan.active(serviceUUIDs: ["FFF0"], allowDuplicates: true)
        XCTAssertEqual(
            tracker.transition(to: planB),
            .startScan(serviceUUIDs: ["FFF0"], allowDuplicates: true)
        )
        XCTAssertEqual(tracker.transition(to: planB), .noChange)

        // Stopping emits stopScan once; repeat stop is noChange
        XCTAssertEqual(tracker.transition(to: .stopped), .stopScan)
        XCTAssertEqual(tracker.transition(to: .stopped), .noChange)

        // Power-off reset forces re-application when Bluetooth returns poweredOn
        XCTAssertEqual(
            tracker.transition(to: planA),
            .startScan(serviceUUIDs: ["FFF0"], allowDuplicates: false)
        )
        tracker.reset()
        XCTAssertEqual(
            tracker.transition(to: planA),
            .startScan(serviceUUIDs: ["FFF0"], allowDuplicates: false)
        )
    }

    func testDiscoveryCoalescerImmediateOnNewOrMetadataChangeAndCoalescesRSSI() {
        var coalescer = BLEDiscoveryCoalescer(minDuplicateInterval: 0.20)
        let idA = UUID()
        let idB = UUID()

        let firstA = BLEDiscoveredPeripheral(
            id: idA,
            name: idA.uuidString,
            rssi: -62,
            advertisedServiceUUIDs: ["FFF0"]
        )
        // 1. Brand-new peripheral emits immediately (0ms delay)
        XCTAssertEqual(
            coalescer.recordDiscovery(previous: nil, current: firstA, nowUptime: 10.00),
            .emitNow
        )

        // 2. Scan-response arrival with localName/manufacturerData also emits immediately (0ms delay)
        let scanRespA = BLEDiscoveredPeripheral(
            id: idA,
            name: "LB260MAX",
            rssi: -61,
            advertisedServiceUUIDs: ["FFF0"],
            manufacturerData: Data([0x4E, 0x42]),
            localName: "LB260MAX"
        )
        XCTAssertEqual(
            coalescer.recordDiscovery(previous: firstA, current: scanRespA, nowUptime: 10.01),
            .emitNow
        )

        // 3. Repeated RSSI-only jitter within 200ms coalesces into a single scheduled flush
        let rssi1 = BLEDiscoveredPeripheral(
            id: idA,
            name: "LB260MAX",
            rssi: -59,
            advertisedServiceUUIDs: ["FFF0"],
            manufacturerData: Data([0x4E, 0x42]),
            localName: "LB260MAX"
        )
        let decision1 = coalescer.recordDiscovery(previous: scanRespA, current: rssi1, nowUptime: 10.05)
        if case .scheduleFlush(let after) = decision1 {
            XCTAssertEqual(after, 0.16, accuracy: 0.005)
        } else {
            XCTFail("Expected .scheduleFlush, got \(decision1)")
        }

        let rssi2 = BLEDiscoveredPeripheral(
            id: idA,
            name: "LB260MAX",
            rssi: -57,
            advertisedServiceUUIDs: ["FFF0"],
            manufacturerData: Data([0x4E, 0x42]),
            localName: "LB260MAX"
        )
        XCTAssertEqual(
            coalescer.recordDiscovery(previous: rssi1, current: rssi2, nowUptime: 10.08),
            .alreadyScheduled
        )

        // 4. Another brand-new peripheral arriving during pending flush emits immediately and clears pending flag
        let firstB = BLEDiscoveredPeripheral(
            id: idB,
            name: "Ninebot-F2",
            rssi: -54,
            advertisedServiceUUIDs: [nusPrimary]
        )
        XCTAssertEqual(
            coalescer.recordDiscovery(previous: nil, current: firstB, nowUptime: 10.10),
            .emitNow
        )
        XCTAssertFalse(coalescer.consumeScheduledFlush(nowUptime: 10.21))

        // 5. After minDuplicateInterval elapses, RSSI-only update emits immediately again
        let rssi3 = BLEDiscoveredPeripheral(
            id: idA,
            name: "LB260MAX",
            rssi: -55,
            advertisedServiceUUIDs: ["FFF0"],
            manufacturerData: Data([0x4E, 0x42]),
            localName: "LB260MAX"
        )
        XCTAssertEqual(
            coalescer.recordDiscovery(previous: rssi2, current: rssi3, nowUptime: 10.35),
            .emitNow
        )
    }

    func testMockBLELinkSessionRecordsAwaitPowerOnModeAndEmitsAwaitingPowerOnState() async throws {
        let broker = MockBLERadioBroker()
        let pid = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: pid,
            name: "BoundController",
            rssi: -48,
            advertisedServiceUUIDs: ["FFF0"]
        ))

        let session = try XCTUnwrap(
            try broker.openSession(
                slot: .controller,
                profile: makeControllerProfile(),
                permission: .readOnlyTelemetry,
                guardPolicy: DenyAllCommandGuardPolicy()
            ) as? MockBLELinkSession
        )

        let states = TestCollector<BLELinkSessionState>()
        session.onStateChanged = { states.append($0) }

        try await session.connect(peripheralID: pid, mode: .awaitPowerOn())

        XCTAssertEqual(session.lastConnectMode, .awaitPowerOn())
        XCTAssertTrue(states.values.contains(.awaitingPowerOn(peripheralName: "BoundController", peripheralID: pid)))
        XCTAssertTrue(states.values.contains(.connecting(peripheralName: "BoundController", peripheralID: pid)))
        XCTAssertTrue(session.state.isConnected)
    }
}
