import ERideDomain
import Foundation
import XCTest
@testable import PluginVehicleM365

// MARK: - Deterministic Offline Mocks (ERideDomain Protocols Only)

private final class MockSecretStore: SecretStoreProtocol, @unchecked Sendable {
    func loadProfileSecret(profileID: UUID, pluginID: String, key: String) -> CredentialLoadResult<Data> {
        .notConfigured
    }
    func saveProfileSecret(_ data: Data, profileID: UUID, pluginID: String, key: String) throws {}
    func deleteProfileSecret(profileID: UUID, pluginID: String, key: String) throws {}
    func loadGlobalSecret(scope: String, key: String) -> CredentialLoadResult<Data> {
        .notConfigured
    }
    func saveGlobalSecret(_ data: Data, scope: String, key: String) throws {}
    func deleteGlobalSecret(scope: String, key: String) throws {}
}

private final class MockRideLogger: RideLoggerProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var entries: [(category: String, message: String)] = []

    func registerSecret(_ secret: String) {}

    func log(_ message: String, category: String) {
        lock.withLock {
            entries.append((category, message))
        }
    }

    func redact(_ text: String) -> String { text }

    func exportText() -> String {
        lock.withLock {
            entries.map { "[\($0.category)] \($0.message)" }.joined(separator: "\n")
        }
    }
}

private final class MockM365LinkSession: BLELinkSessionProtocol, @unchecked Sendable {
    let slotID: BLESlotID
    let permission: BLELinkPermission
    let guardPolicy: any CommandGuardPolicy
    private let lock = NSLock()

    private var _state: BLELinkSessionState = .idle
    private var _connectedPeripheralID: UUID?
    private var _connectedPeripheralName: String?
    private var _discoveredCharacteristics: [String: [String]] = [:]
    private var _lastConnectMode: BLELinkConnectMode?
    private var _writtenFrames: [(wire: Data, auditFrame: Data?, charUUID: String?)] = []
    private var _notifyEnabledCalls: [(enabled: Bool, charUUID: String)] = []

    var onStateChanged: (@Sendable (BLELinkSessionState) -> Void)?
    var onCharacteristicsDiscovered: (@Sendable ([String: [String]]) -> Void)?
    var onValueReceived: (@Sendable (String, Data) -> Void)?
    var onWriteFailure: (@Sendable (String, String) -> Void)?
    var onLog: (@Sendable (String) -> Void)?

    var onConnectOverride: (@Sendable (_ peripheralID: UUID, _ mode: BLELinkConnectMode, _ session: MockM365LinkSession) async throws -> Void)?
    var autoDiscoverOnConnect: Bool = true
    var peripheralDisplayName: String = "MIScooter1234"
    fileprivate weak var broker: MockM365Broker?

    var state: BLELinkSessionState { lock.withLock { _state } }
    var connectedPeripheralID: UUID? { lock.withLock { _connectedPeripheralID } }
    var connectedPeripheralName: String? { lock.withLock { _connectedPeripheralName } }
    var discoveredCharacteristics: [String: [String]] { lock.withLock { _discoveredCharacteristics } }
    var lastConnectMode: BLELinkConnectMode? { lock.withLock { _lastConnectMode } }
    var writtenFrames: [(wire: Data, auditFrame: Data?, charUUID: String?)] { lock.withLock { _writtenFrames } }
    var notifyEnabledCalls: [(enabled: Bool, charUUID: String)] { lock.withLock { _notifyEnabledCalls } }

    init(slotID: BLESlotID, permission: BLELinkPermission, guardPolicy: any CommandGuardPolicy, broker: MockM365Broker? = nil) {
        self.slotID = slotID
        self.permission = permission
        self.guardPolicy = guardPolicy
        self.broker = broker
    }

    func connect(peripheralID: UUID) async throws {
        try await connect(peripheralID: peripheralID, mode: .interactive())
    }

    func connect(peripheralID: UUID, mode: BLELinkConnectMode) async throws {
        lock.withLock { _lastConnectMode = mode }
        if Task.isCancelled {
            throw CancellationError()
        }
        if let broker, !broker.isCurrentSession(self, for: slotID) {
            throw CancellationError()
        }
        if let onConnectOverride {
            try await onConnectOverride(peripheralID, mode, self)
            return
        }
        let chars: [String: [String]] = autoDiscoverOnConnect ? [
            M365VehicleHeadPlugin.nordicServiceUUID: [
                M365VehicleHeadPlugin.nordicWriteUUID,
                M365VehicleHeadPlugin.nordicNotifyUUID
            ]
        ] : [:]
        lock.withLock {
            _connectedPeripheralID = peripheralID
            _connectedPeripheralName = peripheralDisplayName
            _discoveredCharacteristics = chars
            _state = .connected(peripheralName: peripheralDisplayName, peripheralID: peripheralID)
        }
        onStateChanged?(.connected(peripheralName: peripheralDisplayName, peripheralID: peripheralID))
        if autoDiscoverOnConnect {
            onCharacteristicsDiscovered?(chars)
        }
    }

    func disconnect() {
        let prevID = lock.withLock { () -> UUID? in
            let id = _connectedPeripheralID
            _state = .idle
            _connectedPeripheralID = nil
            return id
        }
        if let prevID {
            broker?.releaseLease(peripheralID: prevID, for: slotID)
        }
        onStateChanged?(.idle)
    }

    func write(_ data: Data, auditFrame: Data?, to characteristicUUID: String?) throws {
        let frameToCheck = auditFrame ?? data
        let validation = guardPolicy.validateOutbound(frameToCheck, permission: permission)
        if case .rejected(let reason) = validation {
            throw M365Error.message(reason)
        }
        lock.withLock {
            _writtenFrames.append((data, auditFrame, characteristicUUID))
        }
    }

    func readValue(characteristicUUID: String) {}

    func setNotifyEnabled(_ enabled: Bool, characteristicUUID: String) {
        lock.withLock {
            _notifyEnabledCalls.append((enabled, characteristicUUID))
        }
    }

    func emitIncoming(characteristicUUID: String = M365VehicleHeadPlugin.nordicNotifyUUID, data: Data) {
        onValueReceived?(characteristicUUID, data)
    }
}

private final class MockM365Broker: BLERadioBrokerProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var leases: [UUID: BLESlotID] = [:]
    private var currentSessions: [BLESlotID: MockM365LinkSession] = [:]
    private var _openedSessions: [MockM365LinkSession] = []
    private var _scanCalls: [(slot: BLESlotID, allowDuplicates: Bool)] = []

    var discoveredPeripherals: [BLEDiscoveredPeripheral] = []
    var bluetoothAvailable: Bool = true
    var bluetoothStateDescription: String = "poweredOn"

    var openedSessions: [MockM365LinkSession] { lock.withLock { _openedSessions } }
    var scanCalls: [(slot: BLESlotID, allowDuplicates: Bool)] { lock.withLock { _scanCalls } }

    var onDiscoveredPeripheralsChanged: (@Sendable ([BLEDiscoveredPeripheral]) -> Void)?
    var onBluetoothStateChanged: (@Sendable (Bool, String) -> Void)?
    var onSessionOpened: (@Sendable (MockM365LinkSession) -> Void)?

    func startScan(for slot: BLESlotID, profile: BLELinkProfile, allowDuplicates: Bool) {
        lock.withLock { _scanCalls.append((slot, allowDuplicates)) }
    }

    func stopScan(for slot: BLESlotID) {}

    func retrieveSystemConnectedPeripherals(serviceUUIDs: [String]) -> [BLEDiscoveredPeripheral] { [] }

    func acquireLease(peripheralID: UUID, for slot: BLESlotID) -> Bool {
        lock.withLock {
            if let existing = leases[peripheralID], existing != slot { return false }
            leases[peripheralID] = slot
            return true
        }
    }

    func releaseLease(peripheralID: UUID, for slot: BLESlotID) {
        lock.withLock {
            if leases[peripheralID] == slot {
                leases.removeValue(forKey: peripheralID)
            }
        }
    }

    func leaseHolder(for peripheralID: UUID) -> BLESlotID? {
        lock.withLock { leases[peripheralID] }
    }

    func openSession(
        slot: BLESlotID,
        profile: BLELinkProfile,
        permission: BLELinkPermission,
        guardPolicy: any CommandGuardPolicy
    ) throws -> any BLELinkSessionProtocol {
        let session = MockM365LinkSession(slotID: slot, permission: permission, guardPolicy: guardPolicy, broker: self)
        let prior = lock.withLock { () -> MockM365LinkSession? in
            let prev = currentSessions[slot]
            currentSessions[slot] = session
            _openedSessions.append(session)
            return prev
        }
        prior?.disconnect()
        onSessionOpened?(session)
        return session
    }

    func invalidateSession(_ session: any BLELinkSessionProtocol, for slot: BLESlotID) {
        session.disconnect()
        lock.withLock {
            if let existing = currentSessions[slot], existing === session {
                currentSessions.removeValue(forKey: slot)
            }
        }
    }

    func currentSession(for slot: BLESlotID) -> MockM365LinkSession? {
        lock.withLock { currentSessions[slot] }
    }

    fileprivate func isCurrentSession(_ session: MockM365LinkSession, for slot: BLESlotID) -> Bool {
        lock.withLock { currentSessions[slot] === session }
    }
}

private struct MockLinkError: BLELinkErrorClassifiable {
    let bleLinkErrorKind: BLELinkErrorKind
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.withLock {
            body(&value)
        }
    }
}

private struct SeededPRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x9E37_79B9_7F4A_7C15 : seed
    }

    mutating func nextUInt64() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return state
    }

    mutating func nextInt(_ upperBound: Int) -> Int {
        guard upperBound > 0 else { return 0 }
        return Int(nextUInt64() % UInt64(upperBound))
    }

    mutating func nextBytes(count: Int) -> [UInt8] {
        var out = [UInt8]()
        out.reserveCapacity(count)
        for _ in 0..<count {
            out.append(UInt8(truncatingIfNeeded: nextUInt64() >> 24))
        }
        return out
    }
}

// MARK: - Test Suite

final class PluginVehicleM365Tests: XCTestCase {

    // MARK: - 1. Deterministic Hex Vectors & Checksum

    func testExtended5AA5HexVectorDecodeAndEncode() throws {
        // Verified vector: 5A A5 LEN=01 SRC=3D DST=20 CMD=01 ARG=3E PAYLOAD=[02] -> ~0x009F = 0xFF60 -> [60 FF]
        let raw = try XCTUnwrap(M365Hex.decode("5A A5 01 3D 20 01 3E 02 60 FF"))
        let decoded = try M365Frame.decode(raw)
        XCTAssertEqual(decoded.variant, .extended5AA5)
        XCTAssertEqual(decoded.src, 0x3D)
        XCTAssertEqual(decoded.dst, 0x20)
        XCTAssertEqual(decoded.cmd, 0x01)
        XCTAssertEqual(decoded.arg, 0x3E)
        XCTAssertEqual([UInt8](decoded.payload), [0x02])
        XCTAssertEqual(decoded.encode(), raw)
    }

    func testClassic55AAHexVectorReadRequestAndMotorInfo0xB0Decode() throws {
        // Classic 55 AA read ESC 0xB0 len 0x20:
        // [55, AA, 03, 20, 01, B0, 20, 0B, FF]
        let readHex = try XCTUnwrap(M365Hex.decode("55 AA 03 20 01 B0 20 0B FF"))
        let readReq = M365RegisterField.escMotorInfo.makeReadFrame(variant: .classic55AA)
        XCTAssertEqual(readReq.encode(), readHex)

        let decodedReq = try M365Frame.decode(readHex)
        XCTAssertEqual(decodedReq.variant, .classic55AA)
        XCTAssertEqual(decodedReq.dst, 0x20)
        XCTAssertEqual(decodedReq.cmd, 0x01)
        XCTAssertEqual(decodedReq.arg, 0xB0)
        XCTAssertEqual([UInt8](decodedReq.payload), [0x20])

        // Construct 32-byte 0xB0 motor info response from ESC (addr 0x23)
        var payload = [UInt8](repeating: 0, count: 32)
        payload[0] = 0x04; payload[1] = 0x00 // fault = 4
        payload[2] = 0x01; payload[3] = 0x00 // warning = 1
        payload[4] = 0x00; payload[5] = 0x00 // status flags = 0 (unlocked & on)
        payload[6] = 0x02; payload[7] = 0x00 // riding mode = 2 (Sport)
        payload[8] = 87                      // battery = 87%
        // speed = 23500 m/h = 23.5 km/h (0x5BCC LE -> CC 5B)
        payload[10] = 0xCC; payload[11] = 0x5B
        // controller temp = 365 (36.5 °C, 0x016D LE -> 6D 01)
        payload[20] = 0x6D; payload[21] = 0x01
        // odometer = 123456 m (0x0001E240 LE -> 40 E2 01 00)
        payload[24] = 0x40; payload[25] = 0xE2; payload[26] = 0x01; payload[27] = 0x00

        let replyFrame = M365Frame(
            variant: .classic55AA,
            src: 0x23,
            dst: 0x23,
            cmd: 0x01,
            arg: 0xB0,
            payload: Data(payload)
        )
        let encoded = replyFrame.encode()
        XCTAssertEqual(encoded.count, 40) // LEN=34 + 6 = 40
        let roundTrip = try M365Frame.decode(encoded)

        var state = M365TelemetryState()
        let matched = state.applyFrame(roundTrip, nowUptime: 100.0)
        XCTAssertEqual(matched, .escMotorInfo)
        XCTAssertEqual(state.controllerFaultFlags, 4)
        XCTAssertEqual(state.warningCode, 1)
        XCTAssertEqual(state.controllerGear, 2)
        XCTAssertEqual(state.batteryPercent, 87.0)
        XCTAssertEqual(state.speedKmh ?? -1, 23.5, accuracy: 0.001)
        XCTAssertEqual(state.controllerTempC ?? -999, 36.5, accuracy: 0.01)
        XCTAssertEqual(state.odometerMeters, 123_456)
        XCTAssertEqual(state.mainPowerOn, true)
    }

    func testESCAndBMSRegisterDecodersInBothFramingVariants() throws {
        var state = M365TelemetryState()

        // ESC 0x26 speed = 18.25 km/h (18250 m/h = 0x474A -> 4A 47) in 5A A5
        let speedFrame = M365Frame(variant: .extended5AA5, src: 0x21, dst: 0x3E, cmd: 0x01, arg: 0x26, payload: Data([0x4A, 0x47]))
        XCTAssertEqual(state.applyFrame(try M365Frame.decode(speedFrame.encode()), nowUptime: 1.0), .escSpeed)
        XCTAssertEqual(state.speedKmh ?? -1, 18.25, accuracy: 0.001)

        // ESC 0x25 remaining range = 34.50 km (3450 * 0.01 = 0x0D7A -> 7A 0D)
        let rangeFrame = M365Frame(variant: .classic55AA, dst: 0x23, cmd: 0x01, arg: 0x25, payload: Data([0x7A, 0x0D]))
        XCTAssertEqual(state.applyFrame(try M365Frame.decode(rangeFrame.encode()), nowUptime: 2.0), .escRemainingRange)
        XCTAssertEqual(state.estimatedRangeKm ?? -1, 34.50, accuracy: 0.001)

        // ESC 0x3A riding time = 420 s (0x01A4 -> A4 01)
        let timeFrame = M365Frame(variant: .classic55AA, dst: 0x23, cmd: 0x01, arg: 0x3A, payload: Data([0xA4, 0x01]))
        XCTAssertEqual(state.applyFrame(try M365Frame.decode(timeFrame.encode()), nowUptime: 3.0), .escRidingTime)
        XCTAssertEqual(state.ridingTimeSeconds, 420)

        // BMS 0x34 voltage = 41.25 V (4125 = 0x101D -> 1D 10)
        let voltFrame = M365Frame(variant: .classic55AA, dst: 0x25, cmd: 0x01, arg: 0x34, payload: Data([0x1D, 0x10]))
        XCTAssertEqual(state.applyFrame(try M365Frame.decode(voltFrame.encode()), nowUptime: 4.0), .bmsVoltage)
        XCTAssertEqual(state.batteryVoltageVolts ?? -1, 41.25, accuracy: 0.001)

        // BMS 0x33 current = -12.00 A (-1200 = 0xFB50 -> 50 FB, regen!)
        let currFrame = M365Frame(variant: .classic55AA, dst: 0x25, cmd: 0x01, arg: 0x33, payload: Data([0x50, 0xFB]))
        XCTAssertEqual(state.applyFrame(try M365Frame.decode(currFrame.encode()), nowUptime: 5.0), .bmsCurrent)
        XCTAssertEqual(state.lineCurrentAmps ?? 999, -12.0, accuracy: 0.001)
        XCTAssertEqual(state.powerWatts ?? 999, -495.0, accuracy: 0.1)

        // BMS 0x31 capacity = 7800 mAh (0x1E78 -> 78 1E), 0x32 SOC = 82%, 0x35 temps = (48-20=28, 51-20=31)
        let capFrame = try M365Frame.decode(M365Frame(variant: .classic55AA, dst: 0x25, cmd: 0x01, arg: 0x31, payload: Data([0x78, 0x1E])).encode())
        let socFrame = try M365Frame.decode(M365Frame(variant: .classic55AA, dst: 0x25, cmd: 0x01, arg: 0x32, payload: Data([0x52, 0x00])).encode())
        let tempFrame = try M365Frame.decode(M365Frame(variant: .classic55AA, dst: 0x25, cmd: 0x01, arg: 0x35, payload: Data([48, 51])).encode())
        XCTAssertEqual(state.applyFrame(capFrame, nowUptime: 6.0), .bmsRemainingCapacity)
        XCTAssertEqual(state.applyFrame(socFrame, nowUptime: 7.0), .bmsBatteryPercent)
        XCTAssertEqual(state.applyFrame(tempFrame, nowUptime: 8.0), .bmsTemperatures)
        XCTAssertEqual(state.remainingCapacityMah, 7800)
        XCTAssertEqual(state.batteryPercent, 82)
        XCTAssertEqual(state.bmsTemp1C, 28)
        XCTAssertEqual(state.bmsTemp2C, 31)
    }

    // MARK: - 2. Non-Zero startIndex Data Slice Safety

    func testNonZeroStartIndexDataSlicesAcrossAllParsers() throws {
        let classicRaw = M365RegisterField.escMotorInfo.makeReadFrame(variant: .classic55AA).encode()
        let extendedRaw = try XCTUnwrap(M365Hex.decode("5A A5 01 3E 20 01 B0 20 EF FE"))
        // Recompute valid extended frame via encode to guarantee valid checksum
        let validExtended = M365Frame(variant: .extended5AA5, src: 0x3E, dst: 0x20, cmd: 0x01, arg: 0xB0, payload: Data([0x20])).encode()
        _ = extendedRaw

        let classicSlice = (Data([0xDE, 0xAD, 0xBE, 0xEF]) + classicRaw).dropFirst(4)
        let extendedSlice = (Data([0xAA, 0xBB]) + validExtended).dropFirst(2)
        XCTAssertNotEqual(classicSlice.startIndex, 0)
        XCTAssertNotEqual(extendedSlice.startIndex, 0)

        let decodedClassic = try M365Frame.decode(classicSlice)
        let decodedExtended = try M365Frame.decode(extendedSlice)
        XCTAssertEqual(decodedClassic.arg, 0xB0)
        XCTAssertEqual(decodedExtended.arg, 0xB0)

        let assembler = M365FrameAssembler(variant: .auto)
        let assembled = assembler.feed(classicSlice) + assembler.feed(extendedSlice)
        XCTAssertEqual(assembled.count, 2)

        XCTAssertEqual(M365CommandGuardPolicy.readOnly.validateOutbound(classicSlice, permission: .readOnlyTelemetry), .allowed)
        XCTAssertEqual(M365CommandGuardPolicy.readOnly.validateOutbound(extendedSlice, permission: .readOnlyTelemetry), .allowed)

        // Sliced manufacturerData in matchConfidence
        let ninebotMfrSlice = (Data([0x11, 0x22, 0x33]) + Data([0x4E, 0x42, 0x01, 0x02])).dropFirst(3)
        XCTAssertNotEqual(ninebotMfrSlice.startIndex, 0)
        let plugin = M365VehicleHeadPlugin()
        let peripheral = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "MIScooter9999",
            rssi: -50,
            advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID],
            manufacturerData: Data(ninebotMfrSlice) // note: BLEDiscoveredPeripheral takes Data; test Data slice copy & direct
        )
        XCTAssertEqual(plugin.matchConfidence(for: peripheral), 0)

        var slicePeripheral = peripheral
        slicePeripheral.manufacturerData = (Data([0x99]) + Data([0x43, 0x4E, 0x00])).dropFirst(1)
        XCTAssertNotEqual(slicePeripheral.manufacturerData?.startIndex, 0)
        XCTAssertEqual(plugin.matchConfidence(for: slicePeripheral), 0)
    }

    // MARK: - 3. MTU Fragmentation & Corrupt Checksum Resync

    func testMTUFragmentationGarbagePrefixAndSingleByteChecksumResync() throws {
        let frame1 = M365Frame(variant: .classic55AA, dst: 0x23, cmd: 0x01, arg: 0x26, payload: Data([0xE8, 0x03])).encode() // 1 km/h
        let frame2 = M365Frame(variant: .extended5AA5, src: 0x25, dst: 0x3E, cmd: 0x01, arg: 0x34, payload: Data([0x64, 0x0F])).encode() // 39.40 V

        // Embed valid frame1 right after a fake 55 AA header with bad checksum (so bad header contains a 55 AA inside!)
        var stream = [UInt8]([0xFF, 0x00, 0x55, 0xAA, 0x04, 0x20, 0x01]) // bad fake 55 AA prefix (len=4 -> 10B, bytes 5..6 are 55 AA? let's make byte 5..6 be 55 AA!)
        stream = [0x12, 0x34, 0x55, 0xAA, 0x08] + [UInt8](frame1) + [0x99, 0xAA, 0x5A] + [UInt8](frame2)

        // Feed in 1-byte, 7-byte, and 20-byte chunks
        let assembler = M365FrameAssembler(variant: .auto)
        var decoded: [M365Frame] = []
        var offset = 0
        let chunkSizes = [1, 7, 20, 3, 2]
        var chunkIdx = 0
        while offset < stream.count {
            let size = chunkSizes[chunkIdx % chunkSizes.count]
            let end = min(offset + size, stream.count)
            decoded.append(contentsOf: assembler.feed(Data(stream[offset..<end])))
            offset = end
            chunkIdx += 1
        }

        XCTAssertEqual(decoded.count, 2)
        XCTAssertEqual(decoded[0].variant, .classic55AA)
        XCTAssertEqual(decoded[0].arg, 0x26)
        XCTAssertEqual(decoded[1].variant, .extended5AA5)
        XCTAssertEqual(decoded[1].arg, 0x34)
    }

    func testAssemblerRespectsVariantFilterAndBufferCap() {
        let classic = M365Frame(variant: .classic55AA, dst: 0x23, cmd: 0x01, arg: 0x26, payload: Data([0xE8, 0x03])).encode()
        let extended = M365Frame(variant: .extended5AA5, src: 0x25, dst: 0x3E, cmd: 0x01, arg: 0x34, payload: Data([0x64, 0x0F])).encode()

        let classicOnly = M365FrameAssembler(variant: .classic55AA)
        XCTAssertTrue(classicOnly.feed(extended).isEmpty)
        XCTAssertEqual(classicOnly.feed(classic).count, 1)

        let extOnly = M365FrameAssembler(variant: .extended5AA5)
        XCTAssertTrue(extOnly.feed(classic).isEmpty)
        XCTAssertEqual(extOnly.feed(extended).count, 1)

        // Overflowing with > 2048 garbage bytes still cleanly recovers a trailing valid frame
        let garbage = Data(repeating: 0x77, count: 4096)
        XCTAssertTrue(extOnly.feed(garbage).isEmpty)
        XCTAssertEqual(extOnly.feed(extended).count, 1)
    }

    // MARK: - 4. Sentinel / Out-of-Range Sanitization & Lossy Config

    func testSentinelAndOutOfRangeSanitization() {
        var state = M365TelemetryState()

        // 0xFFFF / 0x7FFF / 0x8000 sentinels must be ignored
        let sentinelSpeed1 = M365Frame(variant: .classic55AA, dst: 0x23, cmd: 0x01, arg: 0x26, payload: Data([0xFF, 0x7F]))
        let sentinelSpeed2 = M365Frame(variant: .classic55AA, dst: 0x23, cmd: 0x01, arg: 0x26, payload: Data([0x00, 0x80]))
        let sentinelRange = M365Frame(variant: .classic55AA, dst: 0x23, cmd: 0x01, arg: 0x25, payload: Data([0xFF, 0xFF]))
        let sentinelVolt = M365Frame(variant: .classic55AA, dst: 0x25, cmd: 0x01, arg: 0x34, payload: Data([0xFF, 0xFF]))
        let outOfRangeVolt = M365Frame(variant: .classic55AA, dst: 0x25, cmd: 0x01, arg: 0x34, payload: Data([0xE8, 0x03])) // 10.00 V (< 20 V)
        let outOfRangeSoc = M365Frame(variant: .classic55AA, dst: 0x25, cmd: 0x01, arg: 0x32, payload: Data([0xC8, 0x00]))  // 200%

        state.applyFrame(sentinelSpeed1)
        state.applyFrame(sentinelSpeed2)
        state.applyFrame(sentinelRange)
        state.applyFrame(sentinelVolt)
        state.applyFrame(outOfRangeVolt)
        state.applyFrame(outOfRangeSoc)

        XCTAssertNil(state.speedKmh)
        XCTAssertNil(state.estimatedRangeKm)
        XCTAssertNil(state.batteryVoltageVolts)
        XCTAssertNil(state.batteryPercent)

        // Invalid length bytes rejected without crash
        XCTAssertThrowsError(try M365Frame.decode(Data([0x55, 0xAA, 0x01, 0x20, 0x01, 0xB0, 0x00, 0x00])))
        XCTAssertThrowsError(try M365Frame.decode(Data([0x55, 0xAA, 0xFF, 0x20, 0x01, 0xB0, 0x00, 0x00])))
        XCTAssertThrowsError(try M365Frame.decode(Data([0x5A, 0xA5, 0xFF, 0x3E, 0x20, 0x01, 0xB0, 0x00, 0x00])))
    }

    func testLossyConfigDecodingAndClamping() throws {
        let json = """
        {
          "frameVariant": "unknown_variant",
          "pollIntervalMs": 99999,
          "autoConnect": false,
          "pollBMS": false
        }
        """
        var profile = VehicleProfile.template(name: "M365", vehiclePluginID: M365VehicleHeadPlugin.pluginID)
        profile.pluginConfigs[M365VehicleHeadPlugin.pluginID] = Data(json.utf8)

        let decoded = M365VehicleConfig.decode(from: profile)
        XCTAssertEqual(decoded.frameVariant, .auto)
        XCTAssertEqual(decoded.pollIntervalMs, M365VehicleConfig.maxPollIntervalMs)
        XCTAssertEqual(decoded.autoConnect, false)
        XCTAssertEqual(decoded.pollBMS, false)

        let lowConfig = M365VehicleConfig(pollIntervalMs: 5)
        XCTAssertEqual(lowConfig.pollIntervalMs, M365VehicleConfig.minPollIntervalMs)
        let data = try XCTUnwrap(lowConfig.encodedData())
        profile.pluginConfigs[M365VehicleHeadPlugin.pluginID] = data
        XCTAssertEqual(M365VehicleConfig.decode(from: profile).pollIntervalMs, M365VehicleConfig.minPollIntervalMs)
    }

    // MARK: - 5. CommandGuardPolicy Rejection Matrix

    func testCommandGuardPolicyMatrix() {
        let policy = M365CommandGuardPolicy.readOnly

        // All whitelisted read registers pass under .readOnlyTelemetry (in both 55 AA & 5A A5)
        for field in M365RegisterField.allCases {
            for variant in [M365FrameVariant.classic55AA, .extended5AA5] {
                let frame = field.makeReadFrame(variant: variant).encode()
                XCTAssertEqual(policy.validateOutbound(frame, permission: .readOnlyTelemetry), .allowed)
                XCTAssertFalse(policy.validateOutbound(frame, permission: .whitelistedDisplayControl).isAllowed)
                XCTAssertFalse(policy.validateOutbound(frame, permission: .explicitUserPairing).isAllowed)
            }
        }

        // Write / control / Mi-Auth opcodes rejected
        for badCmd: UInt8 in [0x02, 0x03, 0x5B, 0x5C, 0x5D, 0x64, 0x65] {
            let frame55 = M365Frame(variant: .classic55AA, dst: 0x20, cmd: badCmd, arg: 0xB0, payload: Data([0x20])).encode()
            let frame5A = M365Frame(variant: .extended5AA5, src: 0x3E, dst: 0x20, cmd: badCmd, arg: 0xB0, payload: Data([0x20])).encode()
            XCTAssertFalse(policy.validateOutbound(frame55, permission: .readOnlyTelemetry).isAllowed)
            XCTAssertFalse(policy.validateOutbound(frame5A, permission: .readOnlyTelemetry).isAllowed)
        }

        // Non-whitelisted registers rejected
        let badEscReg = M365Frame(variant: .classic55AA, dst: 0x20, cmd: 0x01, arg: 0x7D, payload: Data([0x02])).encode()
        let badBmsReg = M365Frame(variant: .classic55AA, dst: 0x22, cmd: 0x01, arg: 0x10, payload: Data([0x02])).encode()
        XCTAssertFalse(policy.validateOutbound(badEscReg, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(policy.validateOutbound(badBmsReg, permission: .readOnlyTelemetry).isAllowed)

        // Wrong destination rejected
        let badDst = M365Frame(variant: .classic55AA, dst: 0x23, cmd: 0x01, arg: 0xB0, payload: Data([0x20])).encode()
        XCTAssertFalse(policy.validateOutbound(badDst, permission: .readOnlyTelemetry).isAllowed)

        // Multi-byte / empty / zero-length payload rejected
        let emptyPayload = M365Frame(variant: .classic55AA, dst: 0x20, cmd: 0x01, arg: 0xB0, payload: Data()).encode()
        let multiPayload = M365Frame(variant: .classic55AA, dst: 0x20, cmd: 0x01, arg: 0xB0, payload: Data([0x20, 0x01])).encode()
        let zeroReadLen = M365Frame(variant: .classic55AA, dst: 0x20, cmd: 0x01, arg: 0xB0, payload: Data([0x00])).encode()
        XCTAssertFalse(policy.validateOutbound(emptyPayload, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(policy.validateOutbound(multiPayload, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(policy.validateOutbound(zeroReadLen, permission: .readOnlyTelemetry).isAllowed)

        // Corrupted checksum rejected
        var corrupt = [UInt8](M365RegisterField.escMotorInfo.makeReadFrame().encode())
        corrupt[corrupt.count - 1] ^= 0xFF
        XCTAssertFalse(policy.validateOutbound(Data(corrupt), permission: .readOnlyTelemetry).isAllowed)
    }

    // MARK: - 6. matchConfidence Collision Rejection

    func testMatchConfidenceAntiNinebotAndGenericRejections() {
        let boundID = UUID()
        let plugin = M365VehicleHeadPlugin(config: M365VehicleConfig(boundPeripheralID: boundID))

        // Bound peripheral -> 100
        XCTAssertEqual(plugin.matchConfidence(for: BLEDiscoveredPeripheral(id: boundID, name: "Scooter", rssi: -50)), 100)

        // Bound peripheral with Ninebot proprietary NUS -> 0 (excluded)
        XCTAssertEqual(
            plugin.matchConfidence(for: BLEDiscoveredPeripheral(
                id: boundID,
                name: "MIScooter",
                rssi: -50,
                advertisedServiceUUIDs: [M365VehicleHeadPlugin.ninebotServiceUUID]
            )),
            0
        )

        // Ninebot Enc2 manufacturer IDs (BE and LE) -> 0 even with Nordic NUS + M365 name
        for mfrBytes: [UInt8] in [
            [0x4E, 0x42, 0x01], [0x42, 0x4E, 0x01],
            [0x4E, 0x43, 0x01], [0x43, 0x4E, 0x01],
            [0x1F, 0x0F, 0x01], [0x0F, 0x1F, 0x01]
        ] {
            let p = BLEDiscoveredPeripheral(
                id: UUID(),
                name: "MIScooter999",
                rssi: -55,
                advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID],
                manufacturerData: Data(mfrBytes)
            )
            XCTAssertEqual(plugin.matchConfidence(for: p), 0)
        }

        // Excluded Ninebot / vendor names -> 0
        for excludedName in ["NB-1234", "NB_99", "NB123", "Ninebot G30", "Segway GT2", "ERideDemo", "LingboMC", "JK-B2A", "ANT-BMS", "DL-BMS", "JBD-SP"] {
            let p = BLEDiscoveredPeripheral(
                id: UUID(),
                name: excludedName,
                rssi: -50,
                advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID]
            )
            XCTAssertEqual(plugin.matchConfidence(for: p), 0, "Expected 0 for excluded name \(excludedName)")
        }

        // Bare Nordic NUS / FFE0 / FFF0 / generic -> 0
        XCTAssertEqual(
            plugin.matchConfidence(for: BLEDiscoveredPeripheral(
                id: UUID(),
                name: "UART Bridge",
                rssi: -60,
                advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID]
            )),
            0
        )
        XCTAssertEqual(
            plugin.matchConfidence(for: BLEDiscoveredPeripheral(
                id: UUID(),
                name: "Unknown",
                rssi: -60,
                advertisedServiceUUIDs: ["FFE0", "FFF0"]
            )),
            0
        )

        // M365 tokens + Nordic NUS -> 90; M365 token without NUS -> 75
        for tokenName in ["MIScooter1234", "M365Pro", "Mi Electric Scooter 3", "Mijia Scooter"] {
            XCTAssertEqual(
                plugin.matchConfidence(for: BLEDiscoveredPeripheral(
                    id: UUID(),
                    name: tokenName,
                    rssi: -50,
                    advertisedServiceUUIDs: [M365VehicleHeadPlugin.nordicServiceUUID]
                )),
                90
            )
            XCTAssertEqual(
                plugin.matchConfidence(for: BLEDiscoveredPeripheral(
                    id: UUID(),
                    name: tokenName,
                    rssi: -50,
                    advertisedServiceUUIDs: []
                )),
                75
            )
        }
    }

    // MARK: - 7. Host Contracts, Slot Bindings, PowerEvidence, Epoch Guard & deinit

    func testSlotBindingsAwaitPowerOnAndFallbackScan() throws {
        let boundID = UUID()
        var profile = VehicleProfile.template(name: "M365", vehiclePluginID: M365VehicleHeadPlugin.pluginID)
        let bindingJSON = """
        {"vehicleHeadPeripheralID":"\(boundID.uuidString)","vehicleHeadPeripheralName":"MIScooter-Bound"}
        """
        profile.pluginConfigs["app.slot_bindings"] = Data(bindingJSON.utf8)

        let broker = MockM365Broker()
        let firstExpectation = expectation(description: "first awaitPowerOn connect attempted")
        let scanExpectation = expectation(description: "fallback scan triggered on peripheralNotFound")

        broker.onSessionOpened = { session in
            session.onConnectOverride = { _, mode, _ in
                if case .awaitPowerOn = mode {
                    firstExpectation.fulfill()
                    throw MockLinkError(bleLinkErrorKind: .peripheralNotFound)
                }
            }
        }

        let plugin = M365VehicleHeadPlugin()
        plugin.onConnectionStateChanged = { state, _ in
            if case .scanning = state {
                scanExpectation.fulfill()
            }
        }
        plugin.start(profile: profile, broker: broker, secretStore: MockSecretStore(), logger: MockRideLogger())

        wait(for: [firstExpectation, scanExpectation], timeout: 3.0)
        XCTAssertTrue(broker.scanCalls.contains(where: { $0.slot == .vehicleHead && $0.allowDuplicates == false }))
        plugin.stop()
    }

    func testManualConnectPowerEvidenceTransitionsAndStop() throws {
        let devID = UUID()
        let config = M365VehicleConfig(autoConnect: false, boundPeripheralID: devID, boundPeripheralName: "MIScooter-1")
        let profile = VehicleProfile.template(
            name: "M365",
            vehiclePluginID: M365VehicleHeadPlugin.pluginID,
            pluginConfigs: [M365VehicleHeadPlugin.pluginID: config.encodedData()!]
        )

        let broker = MockM365Broker()
        let connectedExpectation = expectation(description: "connected session")
        let authExpectation = expectation(description: "authenticated after valid frame")
        let lockedOffExpectation = expectation(description: "ignitionSwitched off on lock flag")
        let stoppedExpectation = expectation(description: "idle and ineligible on stop")

        let flags = LockedBox((sawAuth: false, sawLockedOff: false, sawStoppedIdle: false, sawStoppedIneligible: false))

        let plugin = M365VehicleHeadPlugin(config: config)
        plugin.onConnectionStateChanged = { state, _ in
            if case .connected = state {
                let action: String? = flags.withLock { f in
                    if plugin.isAuthenticated && !f.sawAuth {
                        f.sawAuth = true
                        return "auth"
                    } else if !plugin.isAuthenticated {
                        return "connected"
                    }
                    return nil
                }
                if action == "auth" { authExpectation.fulfill() }
                if action == "connected" { connectedExpectation.fulfill() }
            } else if case .idle = state {
                let shouldFulfill = flags.withLock { f -> Bool in
                    guard f.sawLockedOff, !f.sawStoppedIdle else { return false }
                    f.sawStoppedIdle = true
                    return f.sawStoppedIneligible
                }
                if shouldFulfill {
                    stoppedExpectation.fulfill()
                }
            }
        }
        plugin.onObservation = { obs in
            if let ev = obs.powerEvidence {
                let action = flags.withLock { f -> String? in
                    if ev.tier == .ignitionSwitched && ev.state == .off && !f.sawLockedOff {
                        f.sawLockedOff = true
                        return "lockedOff"
                    } else if ev.tier == .ineligible && ev.state == .unknown && f.sawLockedOff && !f.sawStoppedIneligible {
                        f.sawStoppedIneligible = true
                        return f.sawStoppedIdle ? "stopped" : nil
                    }
                    return nil
                }
                if action == "lockedOff" { lockedOffExpectation.fulfill() }
                if action == "stopped" { stoppedExpectation.fulfill() }
            }
        }

        plugin.start(profile: profile, broker: broker, secretStore: MockSecretStore(), logger: MockRideLogger())
        XCTAssertFalse(plugin.isConnected)
        XCTAssertFalse(plugin.isAuthenticated)
        XCTAssertTrue(broker.openedSessions.isEmpty)

        plugin.triggerManualConnect()
        wait(for: [connectedExpectation], timeout: 3.0)
        XCTAssertFalse(plugin.isAuthenticated) // Still awaiting first valid telemetry frame

        let session = try XCTUnwrap(broker.currentSession(for: .vehicleHead))

        // Send unlocked 0xB0 telemetry -> authenticated = true, PowerEvidence = .ignitionSwitched / .on
        var unlockedPayload = [UInt8](repeating: 0, count: 32)
        unlockedPayload[4] = 0x00; unlockedPayload[5] = 0x00
        unlockedPayload[8] = 75
        let unlockedFrame = M365Frame(variant: .classic55AA, dst: 0x23, cmd: 0x01, arg: 0xB0, payload: Data(unlockedPayload)).encode()
        session.emitIncoming(data: unlockedFrame)
        wait(for: [authExpectation], timeout: 3.0)
        XCTAssertTrue(plugin.isAuthenticated)

        // Send locked 0xB0 telemetry (bit 0x0002 set) -> PowerEvidence = .ignitionSwitched / .off
        var lockedPayload = unlockedPayload
        lockedPayload[4] = 0x02; lockedPayload[5] = 0x00
        let lockedFrame = M365Frame(variant: .classic55AA, dst: 0x23, cmd: 0x01, arg: 0xB0, payload: Data(lockedPayload)).encode()
        session.emitIncoming(data: lockedFrame)
        wait(for: [lockedOffExpectation], timeout: 3.0)

        plugin.stop()
        wait(for: [stoppedExpectation], timeout: 3.0)
        XCTAssertFalse(plugin.isConnected)
        XCTAssertFalse(plugin.isAuthenticated)
        XCTAssertNil(broker.leaseHolder(for: devID))
    }

    func testSupersededSlowConnectFailureDoesNotTearDownHealthyReplacementSession() {
        let dev1 = UUID()
        let dev2 = UUID()
        let broker = MockM365Broker()
        let firstFailedExpectation = expectation(description: "first slow connect returned failure")
        let secondHealthyExpectation = expectation(description: "second session became connected")

        let sessionIndex = LockedBox(0)
        broker.onSessionOpened = { session in
            let idx = sessionIndex.withLock { val -> Int in
                val += 1
                return val
            }
            if idx == 1 {
                session.onConnectOverride = { _, _, _ in
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    firstFailedExpectation.fulfill()
                    throw MockLinkError(bleLinkErrorKind: .connectionTimeout)
                }
            }
        }

        let plugin = M365VehicleHeadPlugin(config: M365VehicleConfig(autoConnect: false))
        let profile = VehicleProfile.template(name: "M365", vehiclePluginID: M365VehicleHeadPlugin.pluginID)
        plugin.onConnectionStateChanged = { state, _ in
            if case .connected(_, let pid) = state, pid == dev2 {
                secondHealthyExpectation.fulfill()
            }
        }

        plugin.start(profile: profile, broker: broker, secretStore: MockSecretStore(), logger: MockRideLogger())
        plugin.connect(deviceID: dev1)
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.03) {
            plugin.connect(deviceID: dev2)
        }

        wait(for: [firstFailedExpectation, secondHealthyExpectation], timeout: 3.0)
        XCTAssertTrue(plugin.isConnected)
        XCTAssertEqual(broker.leaseHolder(for: dev2), .vehicleHead)
        XCTAssertNil(broker.leaseHolder(for: dev1))
        plugin.stop()
    }

    func testDeinitReleasesBrokerLease() {
        let devID = UUID()
        let broker = MockM365Broker()
        let connectedExpectation = expectation(description: "connected before deinit")
        let profile = VehicleProfile.template(
            name: "M365",
            vehiclePluginID: M365VehicleHeadPlugin.pluginID,
            pluginConfigs: [M365VehicleHeadPlugin.pluginID: M365VehicleConfig(autoConnect: false).encodedData()!]
        )

        var plugin: M365VehicleHeadPlugin? = M365VehicleHeadPlugin(config: M365VehicleConfig(autoConnect: false))
        plugin?.onConnectionStateChanged = { state, _ in
            if case .connected = state {
                connectedExpectation.fulfill()
            }
        }
        plugin?.start(profile: profile, broker: broker, secretStore: MockSecretStore(), logger: MockRideLogger())
        plugin?.connect(deviceID: devID)
        wait(for: [connectedExpectation], timeout: 3.0)
        XCTAssertEqual(broker.leaseHolder(for: devID), .vehicleHead)

        plugin = nil
        let deadline = Date().addingTimeInterval(2.0)
        while broker.leaseHolder(for: devID) != nil && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertNil(broker.leaseHolder(for: devID))
    }

    // MARK: - 8. Deterministic 10,000-Iteration SeededPRNG Fuzz Test

    func testDeterministic10000IterationFuzz() {
        var prng = SeededPRNG(seed: 0x3650_55AA_5AA5_2026)
        let assembler = M365FrameAssembler(variant: .auto)
        var telemetry = M365TelemetryState()
        let policy = M365CommandGuardPolicy.readOnly

        for idx in 0..<10_000 {
            let length = prng.nextInt(96)
            var bytes = prng.nextBytes(count: length)

            // Periodically inject valid or semi-valid M365 headers and mutations
            if idx % 5 == 0 && bytes.count >= 4 {
                bytes[0] = (idx % 10 == 0) ? 0x55 : 0x5A
                bytes[1] = (idx % 10 == 0) ? 0xAA : 0xA5
                bytes[2] = UInt8(truncatingIfNeeded: prng.nextInt(256))
            }

            let prefixLen = prng.nextInt(4)
            let rawData = Data(bytes)
            let slicedData: Data
            if prefixLen > 0 {
                slicedData = (Data(prng.nextBytes(count: prefixLen)) + rawData).dropFirst(prefixLen)
            } else {
                slicedData = rawData
            }

            _ = try? M365Frame.decode(slicedData)
            _ = policy.validateOutbound(slicedData, permission: .readOnlyTelemetry)
            for frame in assembler.feed(slicedData) {
                _ = telemetry.applyFrame(frame, nowUptime: TimeInterval(idx))
            }

            if idx % 250 == 0 {
                assembler.reset()
            }
        }
    }
}
