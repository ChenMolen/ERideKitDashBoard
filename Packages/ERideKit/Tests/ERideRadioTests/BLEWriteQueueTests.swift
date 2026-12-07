import ERideDomain
@testable import ERideRadio
import XCTest

private struct AllowAllTestGuardPolicy: CommandGuardPolicy {
    let policyID = "test.allow_all"
    func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        .allowed
    }
}

final class BLEWriteQueueTests: XCTestCase {
    func testMTUChunkingUsesMaxOf20AndNegotiatedMaxWriteLength() async throws {
        // Pure queue verification: 29B packet at MTU 182 -> single chunk
        var largeMTUQueue = BLEWriteQueue(maxDepth: 24)
        let frame29 = Data((0..<29).map { UInt8($0) })
        largeMTUQueue.enqueue(
            data: frame29,
            characteristicUUID: "FFF2",
            preferredMode: .withoutResponse,
            negotiatedMaxWriteLength: 182
        )
        let largeChunk = try XCTUnwrap(largeMTUQueue.nextChunk(canSendWriteWithoutResponse: true))
        XCTAssertEqual(largeChunk.chunk, frame29)
        XCTAssertTrue(largeChunk.isFinalChunkOfPacket)
        XCTAssertTrue(largeMTUQueue.isEmpty)

        // Sub-20 negotiated length clamps to max(20, negotiatedMaxWriteLength) = 20
        var smallMTUQueue = BLEWriteQueue(maxDepth: 24)
        smallMTUQueue.enqueue(
            data: frame29,
            characteristicUUID: "FFF2",
            preferredMode: .withoutResponse,
            negotiatedMaxWriteLength: 12
        )
        let chunk1 = try XCTUnwrap(smallMTUQueue.nextChunk(canSendWriteWithoutResponse: true))
        XCTAssertEqual(chunk1.chunk.count, 20)
        XCTAssertFalse(chunk1.isFinalChunkOfPacket)
        let chunk2 = try XCTUnwrap(smallMTUQueue.nextChunk(canSendWriteWithoutResponse: true))
        XCTAssertEqual(chunk2.chunk.count, 9)
        XCTAssertTrue(chunk2.isFinalChunkOfPacket)
        XCTAssertEqual(chunk1.chunk + chunk2.chunk, frame29)

        // Integration check through MockBLELinkSession
        let broker = MockBLERadioBroker()
        let peripheralID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: "MTUDevice",
            rssi: -45,
            advertisedServiceUUIDs: ["FFF0"]
        ))
        let profile = BLELinkProfile(
            slotID: .controller,
            pluginID: "plugin.mtu",
            serviceUUIDs: ["FFF0"],
            notifyCharacteristicUUIDs: ["FFF1"],
            writeCharacteristicUUIDs: ["FFF2"]
        )
        let session = try XCTUnwrap(
            try broker.openSession(
                slot: .controller,
                profile: profile,
                permission: .whitelistedDisplayControl,
                guardPolicy: AllowAllTestGuardPolicy()
            ) as? MockBLELinkSession
        )
        session.maxWriteLength = 182
        try await session.connect(peripheralID: peripheralID)
        try session.write(frame29, to: "FFF2")
        XCTAssertEqual(session.transmittedChunks.count, 1)
        XCTAssertEqual(session.transmittedChunks[0].chunk, frame29)
    }

    func testEvictionPreservesPartialHeadPacketWhenOffsetGtZero() throws {
        var queue = BLEWriteQueue(maxDepth: 3)
        let packet1 = Data((0..<45).map { UInt8($0) })
        let packet2 = Data([0xAA, 0xBB])
        let packet3 = Data([0xCC, 0xDD])
        let packet4 = Data([0xEE, 0xFF])

        queue.enqueue(data: packet1, characteristicUUID: "FFF2", preferredMode: .withoutResponse, negotiatedMaxWriteLength: 20)
        queue.enqueue(data: packet2, characteristicUUID: "FFF2", preferredMode: .withoutResponse, negotiatedMaxWriteLength: 20)
        queue.enqueue(data: packet3, characteristicUUID: "FFF2", preferredMode: .withoutResponse, negotiatedMaxWriteLength: 20)

        // Transmit first 20 bytes of packet1 -> packets[0].offset becomes 20 (> 0)
        let firstSlice = try XCTUnwrap(queue.nextChunk(canSendWriteWithoutResponse: true))
        XCTAssertEqual(firstSlice.chunk.count, 20)
        XCTAssertEqual(queue.packets[0].offset, 20)

        // Enqueue packet4 at maxDepth=3 -> MUST preserve packets[0] and evict packets[1] (packet2)
        let (_, evictedCount) = queue.enqueue(
            data: packet4,
            characteristicUUID: "FFF2",
            preferredMode: .withoutResponse,
            negotiatedMaxWriteLength: 20
        )
        XCTAssertEqual(evictedCount, 1)
        XCTAssertEqual(queue.count, 3)
        XCTAssertEqual(queue.packets[0].data, packet1)
        XCTAssertEqual(queue.packets[0].offset, 20)
        XCTAssertEqual(queue.packets[1].data, packet3)
        XCTAssertEqual(queue.packets[2].data, packet4)

        // Remaining slices of packet1 reassemble cleanly without mid-frame corruption
        let secondSlice = try XCTUnwrap(queue.nextChunk(canSendWriteWithoutResponse: true))
        let thirdSlice = try XCTUnwrap(queue.nextChunk(canSendWriteWithoutResponse: true))
        XCTAssertEqual(firstSlice.chunk + secondSlice.chunk + thirdSlice.chunk, packet1)
    }

    func testEvictionRemovesOldestHeadPacketWhenOffsetIsZero() {
        var queue = BLEWriteQueue(maxDepth: 3)
        let packet1 = Data([0x01])
        let packet2 = Data([0x02])
        let packet3 = Data([0x03])
        let packet4 = Data([0x04])

        queue.enqueue(data: packet1, characteristicUUID: "FFF2", preferredMode: .withoutResponse, negotiatedMaxWriteLength: 20)
        queue.enqueue(data: packet2, characteristicUUID: "FFF2", preferredMode: .withoutResponse, negotiatedMaxWriteLength: 20)
        queue.enqueue(data: packet3, characteristicUUID: "FFF2", preferredMode: .withoutResponse, negotiatedMaxWriteLength: 20)

        let (_, evictedCount) = queue.enqueue(
            data: packet4,
            characteristicUUID: "FFF2",
            preferredMode: .withoutResponse,
            negotiatedMaxWriteLength: 20
        )
        XCTAssertEqual(evictedCount, 1)
        XCTAssertEqual(queue.packets.map(\.data), [packet2, packet3, packet4])
    }

    func testWithResponseGateAndBackpressure() {
        var queue = BLEWriteQueue(maxDepth: 24)
        queue.enqueue(data: Data([0x01]), characteristicUUID: "FFF2", preferredMode: .withResponse, negotiatedMaxWriteLength: 20)
        queue.enqueue(data: Data([0x02]), characteristicUUID: "FFF2", preferredMode: .withResponse, negotiatedMaxWriteLength: 20)

        XCTAssertNotNil(queue.nextChunk(canSendWriteWithoutResponse: false))
        // Blocked until didCompleteWriteWithResponse
        XCTAssertNil(queue.nextChunk(canSendWriteWithoutResponse: true))
        queue.didCompleteWriteWithResponse()
        XCTAssertNotNil(queue.nextChunk(canSendWriteWithoutResponse: true))
    }

    func testSilentWriteModeMonitorFlipsOnTimeoutAndCancelsOnInboundResponse() async throws {
        var monitor = SilentWriteModeMonitor(
            initialMode: .withoutResponse,
            supportsWithoutResponse: true,
            supportsWithResponse: true,
            timeoutSeconds: 2.5
        )

        monitor.recordWriteSent(at: 10.0)
        XCTAssertNil(monitor.evaluateTimeout(at: 12.0))
        XCTAssertEqual(monitor.evaluateTimeout(at: 12.5), .withResponse)
        XCTAssertEqual(monitor.currentMode, .withResponse)
        XCTAssertEqual(monitor.flipCount, 1)

        // Inbound response cancels unanswered timer
        monitor.recordWriteSent(at: 15.0)
        monitor.recordInboundResponse(at: 16.0)
        XCTAssertNil(monitor.evaluateTimeout(at: 25.0))
        XCTAssertEqual(monitor.currentMode, .withResponse)

        // Next unanswered write flips back to withoutResponse
        monitor.recordWriteSent(at: 30.0)
        XCTAssertEqual(monitor.evaluateTimeout(at: 32.5), .withoutResponse)
        XCTAssertEqual(monitor.flipCount, 2)

        // End-to-end check on MockBLELinkSession
        let broker = MockBLERadioBroker()
        let peripheralID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: "FlipCtrl",
            rssi: -44,
            advertisedServiceUUIDs: ["FFF0"]
        ))
        let profile = BLELinkProfile(
            slotID: .controller,
            pluginID: "plugin.flip",
            serviceUUIDs: ["FFF0"],
            notifyCharacteristicUUIDs: ["FFF1"],
            writeCharacteristicUUIDs: ["FFF2"],
            silentWriteFlipTimeoutSeconds: 1.5
        )
        let session = try XCTUnwrap(
            try broker.openSession(
                slot: .controller,
                profile: profile,
                permission: .whitelistedDisplayControl,
                guardPolicy: AllowAllTestGuardPolicy()
            ) as? MockBLELinkSession
        )
        try await session.connect(peripheralID: peripheralID)
        XCTAssertEqual(session.currentWriteMode(for: "FFF2"), .withoutResponse)

        try session.write(Data([0x01, 0x02]), to: "FFF2")
        let flipped = session.evaluateSilentWriteTimeout(
            for: "FFF2",
            at: ProcessInfo.processInfo.systemUptime + 2.0
        )
        XCTAssertEqual(flipped, .withResponse)
        XCTAssertEqual(session.currentWriteMode(for: "FFF2"), .withResponse)
    }

    func testDataSliceWithNonZeroStartIndexDoesNotTrapInQueueOrMockSession() async throws {
        // 1. Direct BLEWriteQueue with Data.dropFirst(n) and subrange slice (startIndex > 0)
        let rawBytes = Data((0..<60).map { UInt8($0) })
        let droppedSlice = rawBytes.dropFirst(5) // startIndex == 5, count == 55
        XCTAssertGreaterThan(droppedSlice.startIndex, 0)

        var queue = BLEWriteQueue(maxDepth: 24)
        let (enqueued, _) = queue.enqueue(
            data: droppedSlice,
            characteristicUUID: "FFF2",
            preferredMode: .withoutResponse,
            negotiatedMaxWriteLength: 20
        )
        XCTAssertEqual(enqueued.data.startIndex, 0)
        XCTAssertEqual(enqueued.data, Data(droppedSlice))

        var reassembled = Data()
        while let chunk = queue.nextChunk(canSendWriteWithoutResponse: true) {
            XCTAssertEqual(chunk.chunk.startIndex, 0)
            reassembled.append(chunk.chunk)
        }
        XCTAssertEqual(reassembled, Data(droppedSlice))

        // 2. Also verify BLEOutgoingPacket directly constructed with a non-zero startIndex Data slice
        let subSlice = rawBytes[10..<37] // startIndex == 10, count == 27
        XCTAssertGreaterThan(subSlice.startIndex, 0)
        let directPacket = BLEOutgoingPacket(
            id: 99,
            data: subSlice,
            characteristicUUID: "FFF2",
            preferredMode: .withoutResponse,
            maxChunkSize: 20
        )
        XCTAssertEqual(directPacket.data.startIndex, 0)
        XCTAssertEqual(directPacket.data, Data(subSlice))

        // 3. End-to-end MockBLELinkSession.write with sliced payload and sliced auditFrame
        let broker = MockBLERadioBroker()
        let peripheralID = UUID()
        broker.simulateDiscover(BLEDiscoveredPeripheral(
            id: peripheralID,
            name: "SliceDevice",
            rssi: -43,
            advertisedServiceUUIDs: ["FFF0"]
        ))
        let profile = BLELinkProfile(
            slotID: .controller,
            pluginID: "plugin.slice",
            serviceUUIDs: ["FFF0"],
            notifyCharacteristicUUIDs: ["FFF1"],
            writeCharacteristicUUIDs: ["FFF2"]
        )
        let session = try XCTUnwrap(
            try broker.openSession(
                slot: .controller,
                profile: profile,
                permission: .whitelistedDisplayControl,
                guardPolicy: AllowAllTestGuardPolicy()
            ) as? MockBLELinkSession
        )
        session.maxWriteLength = 20
        try await session.connect(peripheralID: peripheralID)

        let payloadSlice = Data([0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]).dropFirst(2)
        let auditSlice = Data([0x01, 0x02, 0x03, 0x04]).dropFirst(1)
        XCTAssertGreaterThan(payloadSlice.startIndex, 0)
        XCTAssertGreaterThan(auditSlice.startIndex, 0)

        try session.write(payloadSlice, auditFrame: auditSlice, to: "FFF2")
        XCTAssertEqual(session.sentWriteRequests.count, 1)
        XCTAssertEqual(session.sentWriteRequests.first?.data, Data(payloadSlice))
        XCTAssertEqual(session.sentWriteRequests.first?.data.startIndex, 0)
        XCTAssertEqual(session.sentWriteRequests.first?.auditFrame, Data(auditSlice))
        XCTAssertEqual(session.sentWriteRequests.first?.auditFrame?.startIndex, 0)
        XCTAssertEqual(session.transmittedChunks.count, 1)
        XCTAssertEqual(session.transmittedChunks.first?.chunk, Data(payloadSlice))

        // Multi-chunk Data slice through MockBLELinkSession
        let longSlice = rawBytes.dropFirst(7) // 53 bytes -> 20 + 20 + 13
        try session.write(longSlice, to: "FFF2")
        let allLongChunks = session.transmittedChunks.dropFirst(1)
        let combined = allLongChunks.reduce(into: Data()) { $0.append($1.chunk) }
        XCTAssertEqual(combined, Data(longSlice))
    }

    func testBLELinkSessionTracksSilentWriteTimersPerCharacteristic() {
        let broker = BLERadioBroker()
        let profile = BLELinkProfile(
            slotID: .controller,
            pluginID: "plugin.multichar",
            serviceUUIDs: ["FFF0"],
            notifyCharacteristicUUIDs: ["FFF1"],
            writeCharacteristicUUIDs: ["FFF2", "FFF3"],
            silentWriteFlipTimeoutSeconds: 1.0
        )
        let session = BLELinkSession(
            slotID: .controller,
            profile: profile,
            permission: .whitelistedDisplayControl,
            guardPolicy: AllowAllTestGuardPolicy(),
            broker: broker,
            bleQueue: DispatchQueue(label: "com.eridekit.test.multichar")
        )

        let exp = expectation(description: "Schedule independent silent-write timers")
        broker.enqueueBarrierForTesting {
            session.writeMonitorsByChar["FFF2"] = SilentWriteModeMonitor(
                initialMode: .withoutResponse,
                supportsWithoutResponse: true,
                supportsWithResponse: true,
                timeoutSeconds: 1.0
            )
            session.writeMonitorsByChar["FFF3"] = SilentWriteModeMonitor(
                initialMode: .withoutResponse,
                supportsWithoutResponse: true,
                supportsWithResponse: true,
                timeoutSeconds: 1.0
            )
            session.scheduleSilentFlipCheckOnQueue(charKey: "FFF2", token: 0)
            session.scheduleSilentFlipCheckOnQueue(charKey: "FFF3", token: 0)

            XCTAssertEqual(Set(session.silentFlipWorkItemsByChar.keys), Set(["FFF2", "FFF3"]))
            session.cancelAllTimersOnQueue()
            XCTAssertTrue(session.silentFlipWorkItemsByChar.isEmpty)
            exp.fulfill()
        }
        wait(for: [exp], timeout: 2.0)
    }
}
