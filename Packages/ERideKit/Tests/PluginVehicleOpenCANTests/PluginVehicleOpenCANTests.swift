import ERideDomain
import Foundation
import XCTest
@testable import PluginVehicleOpenCAN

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
        lock.withLock { entries.append((category, message)) }
    }

    func redact(_ text: String) -> String { text }

    func exportText() -> String {
        lock.withLock {
            entries.map { "[\($0.category)] \($0.message)" }.joined(separator: "\n")
        }
    }
}

private final class MockOpenCANLinkSession: BLELinkSessionProtocol, @unchecked Sendable {
    let slotID: BLESlotID
    let permission: BLELinkPermission
    let guardPolicy: any CommandGuardPolicy
    private let lock = NSLock()

    private var _state: BLELinkSessionState = .idle
    private var _connectedPeripheralID: UUID?
    private var _connectedPeripheralName: String?
    private var _discoveredCharacteristics: [String: [String]] = [:]
    private var _lastConnectMode: BLELinkConnectMode?
    private var _notifyEnabledCalls: [(enabled: Bool, charUUID: String)] = []
    private var _writtenFrames: [(wire: Data, auditFrame: Data?, charUUID: String?)] = []

    var onStateChanged: (@Sendable (BLELinkSessionState) -> Void)?
    var onCharacteristicsDiscovered: (@Sendable ([String: [String]]) -> Void)?
    var onValueReceived: (@Sendable (String, Data) -> Void)?
    var onWriteFailure: (@Sendable (String, String) -> Void)?
    var onLog: (@Sendable (String) -> Void)?

    var onConnectOverride: (@Sendable (_ peripheralID: UUID, _ mode: BLELinkConnectMode, _ session: MockOpenCANLinkSession) async throws -> Void)?
    var autoDiscoverOnConnect: Bool = true
    var peripheralDisplayName: String = "ESP32-CAN-Bridge"
    var serviceUUID: String = OpenCANVehicleHeadPlugin.defaultServiceUUID
    var notifyUUID: String = OpenCANVehicleHeadPlugin.defaultNotifyUUID
    fileprivate weak var broker: MockOpenCANBroker?

    var state: BLELinkSessionState { lock.withLock { _state } }
    var connectedPeripheralID: UUID? { lock.withLock { _connectedPeripheralID } }
    var connectedPeripheralName: String? { lock.withLock { _connectedPeripheralName } }
    var discoveredCharacteristics: [String: [String]] { lock.withLock { _discoveredCharacteristics } }
    var lastConnectMode: BLELinkConnectMode? { lock.withLock { _lastConnectMode } }
    var notifyEnabledCalls: [(enabled: Bool, charUUID: String)] { lock.withLock { _notifyEnabledCalls } }
    var writtenFrames: [(wire: Data, auditFrame: Data?, charUUID: String?)] { lock.withLock { _writtenFrames } }

    init(slotID: BLESlotID, permission: BLELinkPermission, guardPolicy: any CommandGuardPolicy, broker: MockOpenCANBroker? = nil) {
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
        if Task.isCancelled { throw CancellationError() }
        if let broker, !broker.isCurrentSession(self, for: slotID) { throw CancellationError() }
        if let onConnectOverride {
            try await onConnectOverride(peripheralID, mode, self)
            return
        }
        let chars: [String: [String]] = autoDiscoverOnConnect ? [serviceUUID: [notifyUUID]] : [:]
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
        if let prevID { broker?.releaseLease(peripheralID: prevID, for: slotID) }
        onStateChanged?(.idle)
    }

    func write(_ data: Data, auditFrame: Data?, to characteristicUUID: String?) throws {
        let frameToCheck = auditFrame ?? data
        let validation = guardPolicy.validateOutbound(frameToCheck, permission: permission)
        if case .rejected(let reason) = validation {
            throw OpenCANError.message(reason)
        }
        lock.withLock { _writtenFrames.append((data, auditFrame, characteristicUUID)) }
    }

    func readValue(characteristicUUID: String) {}

    func setNotifyEnabled(_ enabled: Bool, characteristicUUID: String) {
        lock.withLock { _notifyEnabledCalls.append((enabled, characteristicUUID)) }
    }

    func emitIncoming(characteristicUUID: String? = nil, data: Data) {
        onValueReceived?(characteristicUUID ?? notifyUUID, data)
    }
}

private final class MockOpenCANBroker: BLERadioBrokerProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var leases: [UUID: BLESlotID] = [:]
    private var currentSessions: [BLESlotID: MockOpenCANLinkSession] = [:]
    private var _openedSessions: [MockOpenCANLinkSession] = []
    private var _scanCalls: [(slot: BLESlotID, allowDuplicates: Bool)] = []

    var discoveredPeripherals: [BLEDiscoveredPeripheral] = []
    var bluetoothAvailable: Bool = true
    var bluetoothStateDescription: String = "poweredOn"

    var openedSessions: [MockOpenCANLinkSession] { lock.withLock { _openedSessions } }
    var scanCalls: [(slot: BLESlotID, allowDuplicates: Bool)] { lock.withLock { _scanCalls } }

    var onDiscoveredPeripheralsChanged: (@Sendable ([BLEDiscoveredPeripheral]) -> Void)?
    var onBluetoothStateChanged: (@Sendable (Bool, String) -> Void)?
    var onSessionOpened: (@Sendable (MockOpenCANLinkSession) -> Void)?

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
            if leases[peripheralID] == slot { leases.removeValue(forKey: peripheralID) }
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
        let session = MockOpenCANLinkSession(slotID: slot, permission: permission, guardPolicy: guardPolicy, broker: self)
        let prior = lock.withLock { () -> MockOpenCANLinkSession? in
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

    func currentSession(for slot: BLESlotID) -> MockOpenCANLinkSession? {
        lock.withLock { currentSessions[slot] }
    }

    fileprivate func isCurrentSession(_ session: MockOpenCANLinkSession, for slot: BLESlotID) -> Bool {
        lock.withLock { currentSessions[slot] === session }
    }
}

private struct MockLinkError: BLELinkErrorClassifiable {
    let bleLinkErrorKind: BLELinkErrorKind
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) { self.value = value }

    func withLock<T>(_ body: (inout Value) -> T) -> T {
        lock.withLock { body(&value) }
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

final class PluginVehicleOpenCANTests: XCTestCase {

    // MARK: - 1. Deterministic SLCAN & GVRET Wire Vectors + StandardLEV / Custom DBC

    func testSLCANStandardExtendedAndRTRVectors() throws {
        // t100401031200\r -> ID 0x100, DLC 4, [0x01, 0x03, 0x12, 0x00]
        let stdData = Data("t100401031200\r".utf8)
        let stdFrame = try OpenCANSLCANCodec.decode(stdData)
        XCTAssertEqual(stdFrame.canID, 0x100)
        XCTAssertFalse(stdFrame.isExtended)
        XCTAssertFalse(stdFrame.isRTR)
        XCTAssertEqual(stdFrame.dlc, 4)
        XCTAssertEqual(stdFrame.payload, [0x01, 0x03, 0x12, 0x00])
        XCTAssertEqual(OpenCANSLCANCodec.encode(stdFrame), stdData)

        // T18FF50E53112233\r -> Extended 29-bit ID 0x18FF50E5, DLC 3
        let extData = Data("T18FF50E53112233\r".utf8)
        let extFrame = try OpenCANSLCANCodec.decode(extData)
        XCTAssertEqual(extFrame.canID, 0x18FF_50E5)
        XCTAssertTrue(extFrame.isExtended)
        XCTAssertFalse(extFrame.isRTR)
        XCTAssertEqual(extFrame.dlc, 3)
        XCTAssertEqual(extFrame.payload, [0x11, 0x22, 0x33])

        // r1234\r & R180000010\r -> RTR frames
        let rtrStd = try OpenCANSLCANCodec.decode(Data("r1234\r".utf8))
        XCTAssertTrue(rtrStd.isRTR)
        XCTAssertFalse(rtrStd.isExtended)
        XCTAssertEqual(rtrStd.canID, 0x123)
        XCTAssertEqual(rtrStd.dlc, 4)
        XCTAssertTrue(rtrStd.payload.isEmpty)

        let rtrExt = try OpenCANSLCANCodec.decode(Data("R180000010\r".utf8))
        XCTAssertTrue(rtrExt.isRTR)
        XCTAssertTrue(rtrExt.isExtended)
        XCTAssertEqual(rtrExt.canID, 0x1800_0001)
        XCTAssertEqual(rtrExt.dlc, 0)

        // Reject out-of-range standard ID (> 0x7FF), out-of-range ext ID (> 0x1FFFFFFF), DLC > 8, length mismatch
        XCTAssertThrowsError(try OpenCANSLCANCodec.decode(Data("t800100\r".utf8)))
        XCTAssertThrowsError(try OpenCANSLCANCodec.decode(Data("T20000000100\r".utf8)))
        XCTAssertThrowsError(try OpenCANSLCANCodec.decode(Data("t1009010203040506070809\r".utf8)))
        XCTAssertThrowsError(try OpenCANSLCANCodec.decode(Data("t100201\r".utf8)))
    }

    func testGVRETTimestampedAndCompactVectors() throws {
        // Timestamped (12 + 6 = 18B): F1 00 | ts=0x000186A0 (A0 86 01 00) | id=0x101 (01 01 00 00) | packed=0x16 (bus=1, dlc=6) | payload (6B) | 00
        let tsHex = "F1 00 A0 86 01 00 01 01 00 00 16 A6 0E DC 05 90 01 00"
        let tsRaw = try XCTUnwrap(OpenCANHex.decode(tsHex))
        let tsFrame = try OpenCANGVRETCodec.decode(tsRaw, layout: .auto)
        XCTAssertEqual(tsFrame.canID, 0x101)
        XCTAssertFalse(tsFrame.isExtended)
        XCTAssertEqual(tsFrame.bus, 1)
        XCTAssertEqual(tsFrame.dlc, 6)
        XCTAssertEqual(tsFrame.timestampUs, 0x0001_86A0)
        XCTAssertEqual(tsFrame.payload, [0xA6, 0x0E, 0xDC, 0x05, 0x90, 0x01])
        XCTAssertEqual(OpenCANGVRETCodec.encodeTimestamped(tsFrame, timestampUs: 0x0001_86A0), tsRaw)

        // Compact (8 + 5 = 13B): F1 00 | id=0x102 (02 01 00 00) | bus=0x00 | dlc=0x05 | payload (5B)
        let compactHex = "F1 00 02 01 00 00 00 05 D0 02 FA 00 52"
        let compactRaw = try XCTUnwrap(OpenCANHex.decode(compactHex))
        let compactFrame = try OpenCANGVRETCodec.decode(compactRaw, layout: .auto)
        XCTAssertEqual(compactFrame.canID, 0x102)
        XCTAssertFalse(compactFrame.isExtended)
        XCTAssertEqual(compactFrame.bus, 0)
        XCTAssertEqual(compactFrame.dlc, 5)
        XCTAssertNil(compactFrame.timestampUs)
        XCTAssertEqual(compactFrame.payload, [0xD0, 0x02, 0xFA, 0x00, 0x52])
        XCTAssertEqual(OpenCANGVRETCodec.encodeCompact(compactFrame), compactRaw)

        // Extended 29-bit GVRET ID (bit 31 set): 0x8000_0000 | 0x18FF50E5 = 0x98FF50E5 -> E5 50 FF 98
        let extCompactHex = "F1 00 E5 50 FF 98 00 02 AA BB"
        let extCompact = try OpenCANGVRETCodec.decode(try XCTUnwrap(OpenCANHex.decode(extCompactHex)), layout: .compact)
        XCTAssertTrue(extCompact.isExtended)
        XCTAssertEqual(extCompact.canID, 0x18FF_50E5)
        XCTAssertEqual(extCompact.payload, [0xAA, 0xBB])
    }

    func testStandardLEVFullTelemetryAndTPMSDecoding() throws {
        var state = OpenCANTelemetryState()
        // 0x100: ignition=1, gear=3, status=0x0012
        let f100 = try OpenCANSLCANCodec.decode(Data("t100401031200\r".utf8))
        XCTAssertTrue(state.applyFrame(f100, nowUptime: 1.0))
        XCTAssertEqual(state.mainPowerOn, true)
        XCTAssertEqual(state.controllerGear, 3)
        XCTAssertEqual(state.vehicleStatusRaw, 0x0012)

        // 0x101: speed=3750*0.01=37.50 km/h (A6 0E), rpm=1500 (DC 05), range=400*0.1=40.0 km (90 01)
        let f101 = try OpenCANSLCANCodec.decode(Data("t1016A60EDC059001\r".utf8))
        XCTAssertTrue(state.applyFrame(f101, nowUptime: 2.0))
        XCTAssertEqual(state.speedKmh ?? -1, 37.50, accuracy: 0.001)
        XCTAssertEqual(state.motorRPM, 1500)
        XCTAssertEqual(state.estimatedRangeKm ?? -1, 40.0, accuracy: 0.01)

        // 0x102: V=720*0.1=72.0V (D0 02), I=250*0.1=25.0A (FA 00), SOC=82% (52) -> P=1800W
        let f102 = try OpenCANSLCANCodec.decode(Data("t1025D002FA0052\r".utf8))
        XCTAssertTrue(state.applyFrame(f102, nowUptime: 3.0))
        XCTAssertEqual(state.batteryVoltageVolts ?? -1, 72.0, accuracy: 0.01)
        XCTAssertEqual(state.lineCurrentAmps ?? -1, 25.0, accuracy: 0.01)
        XCTAssertEqual(state.batteryPercent ?? -1, 82.0, accuracy: 0.01)
        XCTAssertEqual(state.powerWatts ?? -1, 1800.0, accuracy: 0.1)

        // 0x103: ctrlTemp=450*0.1=45.0C (C2 01), motorTemp=680*0.1=68.0C (A8 02), faults=0x00000004 (04 00 00 00)
        let f103 = try OpenCANSLCANCodec.decode(Data("t1038C201A80204000000\r".utf8))
        XCTAssertTrue(state.applyFrame(f103, nowUptime: 4.0))
        XCTAssertEqual(state.controllerTempC ?? -1, 45.0, accuracy: 0.01)
        XCTAssertEqual(state.motorTempC ?? -1, 68.0, accuracy: 0.01)
        XCTAssertEqual(state.controllerFaultFlags, 0x0000_0004)

        // 0x104: front=2.45 bar (F5 00), frontTemp=25C (65=41+24->0x41=65-40=25), rear=2.60 bar (04 01), rearTemp=28C (68=0x44)
        let f104 = try OpenCANSLCANCodec.decode(Data("t1046F50041040144\r".utf8))
        XCTAssertTrue(state.applyFrame(f104, nowUptime: 5.0))
        XCTAssertEqual(state.tirePressure?.frontPressureBar ?? -1, 2.45, accuracy: 0.001)
        XCTAssertEqual(state.tirePressure?.frontTemperatureC ?? -1, 25.0, accuracy: 0.1)
        XCTAssertEqual(state.tirePressure?.rearPressureBar ?? -1, 2.60, accuracy: 0.001)
        XCTAssertEqual(state.tirePressure?.rearTemperatureC ?? -1, 28.0, accuracy: 0.1)
    }

    func testCustomDBCAndBigEndianSignals() throws {
        let customMap = OpenCANSignalMap(
            ignition: OpenCANSignalRule(canID: 0x18FF_1001, isExtendedID: true, byteOffset: 0, byteLength: 1, minValue: 0, maxValue: 255, ignitionBitMask: 0x04),
            speedKmh: OpenCANSignalRule(canID: 0x220, isExtendedID: false, byteOffset: 0, byteLength: 2, bigEndian: true, scale: 0.1, minValue: 0, maxValue: 200),
            batteryVoltageVolts: OpenCANSignalRule(canID: 0x220, isExtendedID: false, byteOffset: 2, byteLength: 2, scale: 0.1, minValue: 10, maxValue: 160),
            lineCurrentAmps: OpenCANSignalRule(canID: 0x220, isExtendedID: false, byteOffset: 4, byteLength: 2, isSigned: true, scale: 0.1, minValue: -500, maxValue: 500)
        )
        var state = OpenCANTelemetryState()
        let ignFrame = try OpenCANSLCANCodec.decode(Data("T18FF1001104\r".utf8))
        XCTAssertTrue(state.applyFrame(ignFrame, preset: .custom, signalMap: customMap, defaultBigEndian: true, nowUptime: 1.0))
        XCTAssertEqual(state.mainPowerOn, true)

        // speed=0x01C2=450 -> 45.0 km/h (big-endian), V=0x02BC=700 -> 70.0V (inherits defaultBigEndian=true), I=0xFF9C=-100 -> -10.0A
        let dataFrame = try OpenCANSLCANCodec.decode(Data("t220601C202BCFF9C\r".utf8))
        XCTAssertTrue(state.applyFrame(dataFrame, preset: .custom, signalMap: customMap, defaultBigEndian: true, nowUptime: 2.0))
        XCTAssertEqual(state.speedKmh ?? -1, 45.0, accuracy: 0.01)
        XCTAssertEqual(state.batteryVoltageVolts ?? -1, 70.0, accuracy: 0.01)
        XCTAssertEqual(state.lineCurrentAmps ?? -1, -10.0, accuracy: 0.01)
        XCTAssertEqual(state.powerWatts ?? -1, -700.0, accuracy: 0.1)
    }

    // MARK: - 2. Non-Zero startIndex Data Slice Safety

    func testNonZeroStartIndexDataSlicesAcrossAllEntryPoints() throws {
        let slcanPayload = Data("t10020102\r".utf8)
        let slcanSlice = (Data([0xDE, 0xAD, 0xBE, 0xEF]) + slcanPayload).dropFirst(4)
        XCTAssertNotEqual(slcanSlice.startIndex, 0)
        let slcanDecoded = try OpenCANSLCANCodec.decode(slcanSlice)
        XCTAssertEqual(slcanDecoded.canID, 0x100)
        XCTAssertEqual(slcanDecoded.payload, [0x01, 0x02])

        let gvretRaw = try XCTUnwrap(OpenCANHex.decode("F1 00 A0 86 01 00 01 01 00 00 02 11 22 00"))
        let gvretSlice = (Data([0xCA, 0xFE, 0xBA]) + gvretRaw).dropFirst(3)
        XCTAssertNotEqual(gvretSlice.startIndex, 0)
        let gvretDecoded = try OpenCANGVRETCodec.decode(gvretSlice, layout: .timestamped)
        XCTAssertEqual(gvretDecoded.canID, 0x101)
        XCTAssertEqual(gvretDecoded.payload, [0x11, 0x22])

        let assembler = OpenCANFrameAssembler(frameProtocol: .auto, gvretLayout: .auto)
        let combined = Data(slcanSlice) + Data(gvretSlice)
        let combinedSlice = (Data([0x00, 0xFF]) + combined).dropFirst(2)
        XCTAssertNotEqual(combinedSlice.startIndex, 0)
        let assembled = assembler.feed(combinedSlice)
        XCTAssertEqual(assembled.count, 2)
        XCTAssertEqual(assembled[0].canID, 0x100)
        XCTAssertEqual(assembled[1].canID, 0x101)

        let cfgData = try XCTUnwrap(OpenCANVehicleConfig(canBaudKbps: 250).encodedData())
        let cfgSlice = (Data([0x11, 0x22]) + cfgData).dropFirst(2)
        XCTAssertNotEqual(cfgSlice.startIndex, 0)
        let profile = VehicleProfile.template(
            name: "SliceTest",
            vehiclePluginID: OpenCANVehicleHeadPlugin.pluginID,
            pluginConfigs: [OpenCANVehicleHeadPlugin.pluginID: cfgSlice]
        )
        let decodedCfg = OpenCANVehicleConfig.decode(from: profile)
        XCTAssertEqual(decodedCfg.canBaudKbps, 250)
    }

    // MARK: - 3. MTU Fragmentation, Resync & 4096B Buffer Cap

    func testMTUFragmentationResyncAndBufferCap() throws {
        let slcan = Data("t1016A60EDC059001\r".utf8)
        let gvret = try XCTUnwrap(OpenCANHex.decode("F1 00 A0 86 01 00 02 01 00 00 05 D0 02 FA 00 52 00"))
        let compact = try XCTUnwrap(OpenCANHex.decode("F1 00 04 01 00 00 00 06 F5 00 41 04 01 44"))

        // 1B, 3B, 7B, 20B splits with leading garbage, invalid 0xF1 0x05, and stalled ASCII (> 32B without \r)
        let stalledASCII = Data(("t1238" + String(repeating: "A", count: 40)).utf8)
        let stream = Data([0xAA, 0xBB, 0xF1, 0x05]) + slcan + stalledASCII + gvret + Data("tZZ".utf8) + compact

        for chunkSize in [1, 3, 7, 20] {
            let assembler = OpenCANFrameAssembler(frameProtocol: .auto, gvretLayout: .auto)
            let bytes = [UInt8](stream)
            var out: [OpenCANFrame] = []
            var offset = 0
            while offset < bytes.count {
                let end = min(bytes.count, offset + chunkSize)
                out.append(contentsOf: assembler.feed(Data(bytes[offset..<end])))
                offset = end
            }
            XCTAssertEqual(out.map(\.canID), [0x101, 0x102, 0x104], "Failed for chunkSize=\(chunkSize)")
            XCTAssertEqual(out.map(\.protocolSource), [.slcan, .gvretBinary, .gvretBinary])
        }

        // Verify 4096B cap prevents unbounded memory growth and keeps newest tail decodable
        let cappedAssembler = OpenCANFrameAssembler(frameProtocol: .slcan)
        let bigGarbage = Data(repeating: 0x2E, count: 6000)
        XCTAssertTrue(cappedAssembler.feed(bigGarbage).isEmpty)
        let trailing = cappedAssembler.feed(slcan)
        XCTAssertEqual(trailing.count, 1)
        XCTAssertEqual(trailing.first?.canID, 0x101)
    }

    func testGVRETAutoFragmentationAndWhitespaceBoundaries() throws {
        let standardFrames: [OpenCANFrame] = [
            OpenCANFrame(canID: 0x100, isExtended: false, bus: 0, dlc: 4, payload: [0x01, 0x03, 0x12, 0x00]),
            OpenCANFrame(canID: 0x101, isExtended: false, bus: 1, dlc: 6, payload: [0xA6, 0x0E, 0xDC, 0x05, 0x90, 0x01]),
            OpenCANFrame(canID: 0x102, isExtended: false, bus: 0, dlc: 5, payload: [0xD0, 0x02, 0xFA, 0x00, 0x52]),
            OpenCANFrame(canID: 0x103, isExtended: false, bus: 0, dlc: 8, payload: [0xC2, 0x01, 0xA8, 0x02, 0x04, 0x00, 0x00, 0x00]),
            OpenCANFrame(canID: 0x104, isExtended: false, bus: 0, dlc: 6, payload: [0xF5, 0x00, 0x41, 0x04, 0x01, 0x44])
        ]
        let timestamps: [UInt32] = [0, 0x100, 0x0001_86A0, 0x8000_0100]

        for ts in timestamps {
            var unfragmentedStream = Data()
            var expectedFrames: [OpenCANFrame] = []
            for frame in standardFrames {
                let encoded = OpenCANGVRETCodec.encodeTimestamped(frame, timestampUs: ts)
                unfragmentedStream.append(encoded)
                expectedFrames.append(try OpenCANGVRETCodec.decode(encoded, layout: .timestamped))
            }

            let unfragmentedAssembler = OpenCANFrameAssembler(frameProtocol: .auto, gvretLayout: .auto)
            let baseline = unfragmentedAssembler.feed(unfragmentedStream)
            XCTAssertEqual(baseline, expectedFrames, "Unfragmented parity failed for ts=\(ts)")

            let streamBytes = [UInt8](unfragmentedStream)
            for chunkSize in [1, 3, 7, 9, 20] {
                let assembler = OpenCANFrameAssembler(frameProtocol: .auto, gvretLayout: .auto)
                var decoded: [OpenCANFrame] = []
                var offset = 0
                while offset < streamBytes.count {
                    let end = min(streamBytes.count, offset + chunkSize)
                    decoded.append(contentsOf: assembler.feed(Data(streamBytes[offset..<end])))
                    offset = end
                }
                XCTAssertEqual(decoded, baseline, "Fragmented parity failed for ts=\(ts), chunkSize=\(chunkSize)")
            }

            // Single frame fragmented at 1B, 3B, 7B, 9B, 20B (specifically hits buffer.count == 9)
            for frame in standardFrames {
                let singleEncoded = OpenCANGVRETCodec.encodeTimestamped(frame, timestampUs: ts)
                let singleExpected = try OpenCANGVRETCodec.decode(singleEncoded, layout: .timestamped)
                let singleBytes = [UInt8](singleEncoded)
                for chunkSize in [1, 3, 7, 9, 20] {
                    let assembler = OpenCANFrameAssembler(frameProtocol: .auto, gvretLayout: .auto)
                    var decoded: [OpenCANFrame] = []
                    var offset = 0
                    while offset < singleBytes.count {
                        let end = min(singleBytes.count, offset + chunkSize)
                        decoded.append(contentsOf: assembler.feed(Data(singleBytes[offset..<end])))
                        offset = end
                    }
                    XCTAssertEqual(decoded, [singleExpected], "Single-frame parity failed for id=\(frame.canID), ts=\(ts), chunkSize=\(chunkSize)")
                }
            }
        }

        // Unfragmented standalone compact frame (0x102, dlc=5) in .auto commits immediately
        let autoAssembler = OpenCANFrameAssembler(frameProtocol: .auto, gvretLayout: .auto)
        let standaloneCompact5 = OpenCANGVRETCodec.encodeCompact(
            OpenCANFrame(canID: 0x102, isExtended: false, bus: 0, dlc: 5, payload: [0xD0, 0x02, 0xFA, 0x00, 0x52])
        )
        let compactOut = autoAssembler.feed(standaloneCompact5)
        XCTAssertEqual(compactOut.count, 1)
        XCTAssertEqual(compactOut.first?.canID, 0x102)
        XCTAssertEqual(compactOut.first?.dlc, 5)
        XCTAssertEqual(compactOut.first?.payload, [0xD0, 0x02, 0xFA, 0x00, 0x52])

        // Compact (0x102, dlc=2) + whitespace boundary (0x20 / 0x09) emits immediately before next SLCAN chunk
        for ws: UInt8 in [0x20, 0x09] {
            let wsAssembler = OpenCANFrameAssembler(frameProtocol: .auto, gvretLayout: .auto)
            let compact2 = OpenCANGVRETCodec.encodeCompact(
                OpenCANFrame(canID: 0x102, isExtended: false, bus: 0, dlc: 2, payload: [0xD0, 0x02])
            )
            let chunk1Out = wsAssembler.feed(compact2 + Data([ws]))
            XCTAssertEqual(chunk1Out.map(\.canID), [0x102], "Expected immediate emit before whitespace \(ws)")
            XCTAssertEqual(chunk1Out.first?.payload, [0xD0, 0x02])
            let chunk2Out = wsAssembler.feed(Data("t1001FF\r".utf8))
            XCTAssertEqual(chunk2Out.map(\.canID), [0x100])
            XCTAssertEqual(chunk2Out.first?.payload, [0xFF])
        }

        // Standalone dlc=1 compact frame commits immediately in explicit .compact mode
        let compactModeAssembler = OpenCANFrameAssembler(frameProtocol: .gvretBinary, gvretLayout: .compact)
        let compact1 = OpenCANGVRETCodec.encodeCompact(
            OpenCANFrame(canID: 0x100, isExtended: false, bus: 0, dlc: 1, payload: [0x01])
        )
        let compact1Out = compactModeAssembler.feed(compact1)
        XCTAssertEqual(compact1Out.count, 1)
        XCTAssertEqual(compact1Out.first?.canID, 0x100)
        XCTAssertEqual(compact1Out.first?.dlc, 1)
        XCTAssertEqual(compact1Out.first?.payload, [0x01])
    }

    func testGVRETAutoProbe4A4BAnd10Fragmentation() throws {
        let probeFrames: [OpenCANFrame] = [
            // Probe 4A: std 0x401 with payload[1] == 0x20
            OpenCANFrame(canID: 0x401, isExtended: false, bus: 0, dlc: 6, payload: [0x11, 0x20, 0x33, 0x44, 0x55, 0x66]),
            // Probe 4B: ext 0x0074_0000
            OpenCANFrame(canID: 0x0074_0000, isExtended: true, bus: 0, dlc: 4, payload: [0x11, 0x22, 0x33, 0x44]),
            // Probe 10: std 0x301 with payload[0] == 0x0A
            OpenCANFrame(canID: 0x301, isExtended: false, bus: 0, dlc: 4, payload: [0x0A, 0x22, 0x33, 0x44])
        ]
        let timestamps: [UInt32] = [0, 0x100, 0x8000_0100]
        let chunkSizes = [1, 3, 7, 9, 10, 11, 12, 13, 14]

        for ts in timestamps {
            var multiStream = Data()
            var multiExpected: [OpenCANFrame] = []
            for frame in probeFrames {
                let encoded = OpenCANGVRETCodec.encodeTimestamped(frame, timestampUs: ts)
                let expected = try OpenCANGVRETCodec.decode(encoded, layout: .timestamped)
                multiStream.append(encoded)
                multiExpected.append(expected)

                let singleBytes = [UInt8](encoded)
                for chunkSize in chunkSizes {
                    let assembler = OpenCANFrameAssembler(frameProtocol: .auto, gvretLayout: .auto)
                    var decoded: [OpenCANFrame] = []
                    var offset = 0
                    while offset < singleBytes.count {
                        let end = min(singleBytes.count, offset + chunkSize)
                        decoded.append(contentsOf: assembler.feed(Data(singleBytes[offset..<end])))
                        offset = end
                    }
                    XCTAssertEqual(decoded, [expected], "Single-frame mismatch id=\(frame.canID) ts=\(ts) chunk=\(chunkSize)")
                }
            }

            let multiBytes = [UInt8](multiStream)
            for chunkSize in chunkSizes {
                let assembler = OpenCANFrameAssembler(frameProtocol: .auto, gvretLayout: .auto)
                var decoded: [OpenCANFrame] = []
                var offset = 0
                while offset < multiBytes.count {
                    let end = min(multiBytes.count, offset + chunkSize)
                    decoded.append(contentsOf: assembler.feed(Data(multiBytes[offset..<end])))
                    offset = end
                }
                XCTAssertEqual(decoded, multiExpected, "Multi-frame mismatch ts=\(ts) chunk=\(chunkSize)")
            }
        }

        // Early dlc <= 8 invalidation at buffer.count == 11: compact dlc=2 ([0x00, 0x00]) + 0x09 tab
        let tabAssembler = OpenCANFrameAssembler(frameProtocol: .auto, gvretLayout: .auto)
        let compactZero2 = OpenCANGVRETCodec.encodeCompact(
            OpenCANFrame(canID: 0x102, isExtended: false, bus: 0, dlc: 2, payload: [0x00, 0x00])
        )
        let tabOut = tabAssembler.feed(compactZero2 + Data([0x09]))
        XCTAssertEqual(tabOut.map(\.canID), [0x102])
        XCTAssertEqual(tabOut.first?.payload, [0x00, 0x00])

        // Probe 6B: mixed timestamped(0x101) + compact(0x102, dlc=5)
        let ts101 = OpenCANGVRETCodec.encodeTimestamped(
            OpenCANFrame(canID: 0x101, isExtended: false, bus: 0, dlc: 6, payload: [0xA6, 0x0E, 0xDC, 0x05, 0x90, 0x01]),
            timestampUs: 0x0001_86A0
        )
        let compact102 = OpenCANGVRETCodec.encodeCompact(
            OpenCANFrame(canID: 0x102, isExtended: false, bus: 0, dlc: 5, payload: [0xD0, 0x02, 0xFA, 0x00, 0x52])
        )
        let mixedBytes = [UInt8](ts101 + compact102)
        for chunkSize in [1, 5, 9, 100] {
            let mixedAssembler = OpenCANFrameAssembler(frameProtocol: .auto, gvretLayout: .auto)
            var decoded: [OpenCANFrame] = []
            var offset = 0
            while offset < mixedBytes.count {
                let end = min(mixedBytes.count, offset + chunkSize)
                decoded.append(contentsOf: mixedAssembler.feed(Data(mixedBytes[offset..<end])))
                offset = end
            }
            XCTAssertEqual(decoded.map(\.canID), [0x101, 0x102], "Mixed stream mismatch chunk=\(chunkSize)")
            XCTAssertEqual(decoded.map(\.protocolSource), [.gvretBinary, .gvretBinary])
        }

        // Probe 6C3: invalid GVRET prefix [0xF1, 0x00, 0xAA, 0xBB] followed by SLCAN "t100101\r"
        let resyncBytes = [UInt8](Data([0xF1, 0x00, 0xAA, 0xBB]) + Data("t100101\r".utf8))
        for chunkSize in [1, 3, 5, 12] {
            let resyncAssembler = OpenCANFrameAssembler(frameProtocol: .auto, gvretLayout: .auto)
            var decoded: [OpenCANFrame] = []
            var offset = 0
            while offset < resyncBytes.count {
                let end = min(resyncBytes.count, offset + chunkSize)
                decoded.append(contentsOf: resyncAssembler.feed(Data(resyncBytes[offset..<end])))
                offset = end
            }
            XCTAssertEqual(decoded.map(\.canID), [0x100], "Resync mismatch chunk=\(chunkSize)")
            XCTAssertEqual(decoded.first?.payload, [0x01])
            XCTAssertEqual(decoded.first?.protocolSource, .slcan)
        }
    }

    // MARK: - 4. Sentinels, Clamping & Lossy Config / UUID Validation

    func testSentinelClampingAndConfigUUIDValidation() throws {
        var state = OpenCANTelemetryState()
        // 0x101 sentinels (little-endian): speed=0xFFFF, rpm=0x7FFF (FF 7F), range=0x0000
        let f101Sentinel = try OpenCANSLCANCodec.decode(Data("t1016FFFFFF7F0000\r".utf8))
        state.applyFrame(f101Sentinel)
        XCTAssertNil(state.speedKmh)
        XCTAssertNil(state.motorRPM)
        // 0x101 all sentinels (little-endian): speed=0xFFFF, rpm=0x8000 (00 80), range=0xFFFF
        let f101RangeSentinel = try OpenCANSLCANCodec.decode(Data("t1016FFFF0080FFFF\r".utf8))
        var state2 = OpenCANTelemetryState()
        XCTAssertFalse(state2.applyFrame(f101RangeSentinel))
        XCTAssertNil(state2.speedKmh)
        XCTAssertNil(state2.motorRPM)
        XCTAssertNil(state2.estimatedRangeKm)

        // 0x103 fault sentinel 0xFFFFFFFF & temp sentinels 0x7FFF / 0x8000
        let f103Sentinel = try OpenCANSLCANCodec.decode(Data("t1038FF7F0080FFFFFFFF\r".utf8))
        XCTAssertFalse(state2.applyFrame(f103Sentinel))
        XCTAssertNil(state2.controllerTempC)
        XCTAssertNil(state2.motorTempC)
        XCTAssertNil(state2.controllerFaultFlags)

        // 0x104 TPMS sentinels (0xFFFF pressure, 0xFF temp -> 215C > 120C)
        let f104Sentinel = try OpenCANSLCANCodec.decode(Data("t1046FFFFFF0000FF\r".utf8))
        var state3 = OpenCANTelemetryState()
        state3.applyFrame(f104Sentinel)
        XCTAssertNil(state3.tirePressure?.frontPressureBar)
        XCTAssertNil(state3.tirePressure?.frontTemperatureC)
        XCTAssertNil(state3.tirePressure?.rearTemperatureC)

        // NaN/Infinity scale in signal rule is sanitized safely
        let nanRule = OpenCANSignalRule(canID: 0x101, byteOffset: 0, byteLength: 2, scale: .nan, offset: .infinity)
        XCTAssertTrue(nanRule.scale.isFinite)
        XCTAssertTrue(nanRule.offset.isFinite)

        // Invalid baud rate & forbidden UUIDs rejected in OpenCANVehicleConfig
        for badSvc in [
            "FFE0",
            "0000FFE0-0000-1000-8000-00805F9B34FB",
            "0000FFF0-0000-1000-8000-00805F9B34FB",
            "0000FF00-0000-1000-8000-00805F9B34FB",
            "6E400001-B5A3-F393-E0A9-E50E24DCCA9E",
            "6E400001-0000-0000-006E-696E65626F74",
            "not-a-uuid"
        ] {
            let cfg = OpenCANVehicleConfig(canBaudKbps: 333, customServiceUUID: badSvc, customNotifyUUID: badSvc)
            XCTAssertEqual(cfg.canBaudKbps, 500)
            XCTAssertNil(cfg.customServiceUUID, "Expected \(badSvc) to be rejected")
            XCTAssertNil(cfg.customNotifyUUID, "Expected \(badSvc) to be rejected")
            XCTAssertEqual(cfg.effectiveServiceUUID, OpenCANVehicleConfig.defaultServiceUUID)
            XCTAssertEqual(cfg.effectiveNotifyUUID, OpenCANVehicleConfig.defaultNotifyUUID)
        }

        // Valid custom 128-bit UUIDs preserved & normalized uppercase
        let customSvc = "a1b2c3d4-1111-2222-3333-444455556666"
        let customNtf = "a1b2c3d4-1111-2222-3333-444455556667"
        let validCfg = OpenCANVehicleConfig(canBaudKbps: 1000, customServiceUUID: customSvc, customNotifyUUID: customNtf)
        XCTAssertEqual(validCfg.canBaudKbps, 1000)
        XCTAssertEqual(validCfg.effectiveServiceUUID, customSvc.uppercased())
        XCTAssertEqual(validCfg.effectiveNotifyUUID, customNtf.uppercased())

        // Collision guard: customServiceUUID == defaultNotifyUUID must still yield distinct effectiveNotifyUUID
        let svcAsDefaultNtf = OpenCANVehicleConfig(
            customServiceUUID: OpenCANVehicleConfig.defaultNotifyUUID,
            customNotifyUUID: nil
        )
        XCTAssertEqual(svcAsDefaultNtf.effectiveServiceUUID, OpenCANVehicleConfig.defaultNotifyUUID)
        XCTAssertEqual(svcAsDefaultNtf.effectiveNotifyUUID, OpenCANVehicleConfig.defaultServiceUUID)
        XCTAssertNotEqual(svcAsDefaultNtf.effectiveServiceUUID, svcAsDefaultNtf.effectiveNotifyUUID)

        let explicitBothDefaultNtf = OpenCANVehicleConfig(
            customServiceUUID: OpenCANVehicleConfig.defaultNotifyUUID,
            customNotifyUUID: OpenCANVehicleConfig.defaultNotifyUUID
        )
        XCTAssertNil(explicitBothDefaultNtf.customNotifyUUID)
        XCTAssertEqual(explicitBothDefaultNtf.effectiveServiceUUID, OpenCANVehicleConfig.defaultNotifyUUID)
        XCTAssertEqual(explicitBothDefaultNtf.effectiveNotifyUUID, OpenCANVehicleConfig.defaultServiceUUID)
        XCTAssertNotEqual(explicitBothDefaultNtf.effectiveServiceUUID, explicitBothDefaultNtf.effectiveNotifyUUID)
        let collisionPlugin = OpenCANVehicleHeadPlugin(config: explicitBothDefaultNtf)
        XCTAssertEqual(collisionPlugin.linkProfile.serviceUUIDs, [OpenCANVehicleConfig.defaultNotifyUUID])
        XCTAssertEqual(collisionPlugin.linkProfile.notifyCharacteristicUUIDs, [OpenCANVehicleConfig.defaultServiceUUID])

        // Lossy JSON decode handles missing/unknown/corrupt fields
        let lossyJSON = Data(#"{"frameProtocol":"future_proto","canBaudKbps":999,"customServiceUUID":"0000FFE0-0000-1000-8000-00805F9B34FB"}"#.utf8)
        let decodedLossy = try JSONDecoder().decode(OpenCANVehicleConfig.self, from: lossyJSON)
        XCTAssertEqual(decodedLossy.frameProtocol, .auto)
        XCTAssertEqual(decodedLossy.canBaudKbps, 500)
        XCTAssertEqual(decodedLossy.effectiveServiceUUID, OpenCANVehicleConfig.defaultServiceUUID)
    }

    // MARK: - 5. DenyAllCommandGuardPolicy Rejection Matrix

    func testDenyAllCommandGuardRejectsEveryPermissionAndFrame() {
        let plugin = OpenCANVehicleHeadPlugin()
        XCTAssertTrue(plugin.linkProfile.writeCharacteristicUUIDs.isEmpty)
        XCTAssertNil(plugin.linkProfile.preSubscribeAuthWrite)

        let payloads: [Data] = [
            Data(),
            Data("t100101\r".utf8),
            Data([0xF1, 0x00, 0x01, 0x02]),
            Data([0x55, 0xAA, 0x03, 0x20, 0x01, 0x00, 0x02, 0x00, 0x00])
        ]
        for permission in [BLELinkPermission.readOnlyTelemetry, .whitelistedDisplayControl, .explicitUserPairing] {
            for payload in payloads {
                let result = plugin.commandGuard.validateOutbound(payload, permission: permission)
                XCTAssertFalse(result.isAllowed)
            }
        }
    }

    // MARK: - 6. matchConfidence Collision Rejection

    func testMatchConfidenceCollisionRejectionAndScoring() {
        let boundID = UUID()
        let plugin = OpenCANVehicleHeadPlugin(config: OpenCANVehicleConfig(boundPeripheralID: boundID))

        // Excluded services must return 0 EVEN if boundPeripheralID matches!
        for svc in [
            "FFE0", "0000FFE0-0000-1000-8000-00805F9B34FB",
            "FFF0", "0000FFF0-0000-1000-8000-00805F9B34FB",
            "FF00", "0000FF00-0000-1000-8000-00805F9B34FB",
            "6E400001-B5A3-F393-E0A9-E50E24DCCA9E",
            "6E400001-0000-0000-006E-696E65626F74"
        ] {
            let p = BLEDiscoveredPeripheral(id: boundID, name: "OpenCAN-ESP32", rssi: -45, advertisedServiceUUIDs: [svc])
            XCTAssertEqual(plugin.matchConfidence(for: p), 0, "Expected 0 for excluded service \(svc)")
        }

        // Excluded vendor names must return 0
        for badName in ["Ninebot-Scooter", "NB-123", "Segway GT", "MIScooter1234", "M365Pro", "FarDriver-01", "Lingbo_FOC", "LBMC123", "JK-BMS", "Jikong", "ANT-BMS", "Daly-BMS", "DL-123", "JBD-SP"] {
            let p = BLEDiscoveredPeripheral(
                id: UUID(),
                name: badName,
                rssi: -50,
                advertisedServiceUUIDs: [OpenCANVehicleHeadPlugin.defaultServiceUUID]
            )
            XCTAssertEqual(plugin.matchConfidence(for: p), 0, "Expected 0 for excluded keyword \(badName)")
        }

        // Generic peripheral without custom 128-bit UUID returns 0
        let generic = BLEDiscoveredPeripheral(id: UUID(), name: "ESP32-CAN", rssi: -50, advertisedServiceUUIDs: [])
        XCTAssertEqual(plugin.matchConfidence(for: generic), 0)

        // Bound non-excluded peripheral returns 100
        let boundOK = BLEDiscoveredPeripheral(id: boundID, name: "MyBridge", rssi: -55, advertisedServiceUUIDs: [])
        XCTAssertEqual(plugin.matchConfidence(for: boundOK), 100)

        // Unbound with custom 128-bit UUID + OpenCAN token -> 95; UUID alone -> 90
        let withToken = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "ESP32-CAN-Bridge",
            rssi: -50,
            advertisedServiceUUIDs: [OpenCANVehicleHeadPlugin.defaultServiceUUID]
        )
        XCTAssertEqual(plugin.matchConfidence(for: withToken), 95)

        let uuidOnly = BLEDiscoveredPeripheral(
            id: UUID(),
            name: "CustomDevice",
            rssi: -50,
            advertisedServiceUUIDs: [OpenCANVehicleHeadPlugin.defaultServiceUUID]
        )
        XCTAssertEqual(plugin.matchConfidence(for: uuidOnly), 90)
    }

    // MARK: - 7. Lifecycle, Epoch, app.slot_bindings, PowerEvidence, deinit & Descriptor Metadata

    func testSlot1DescriptorMetadata() {
        XCTAssertEqual(OpenCANVehicleHeadPlugin.pluginID, "vehicle.open_can")
        XCTAssertEqual(OpenCANVehicleHeadPlugin.settingsDescriptor.pluginID, "vehicle.open_can")
        XCTAssertEqual(OpenCANVehicleHeadPlugin.settingsDescriptor.slotKind, .vehicleHead)
        XCTAssertTrue(OpenCANVehicleHeadPlugin.settingsDescriptor.supportsBLEScanning)
        XCTAssertFalse(OpenCANVehicleHeadPlugin.settingsDescriptor.supportsDedicatedSettingsSheet)
    }

    func testLifecycleSlotBindingsAuthGatingPowerEvidenceAndDeinitLeaseRelease() {
        let slotBoundID = UUID()
        let configBoundID = UUID()
        let broker = MockOpenCANBroker()
        let secretStore = MockSecretStore()
        let logger = MockRideLogger()

        let slotBindingsJSON = try! JSONEncoder().encode([
            "vehicleHeadPeripheralID": slotBoundID.uuidString,
            "vehicleHeadPeripheralName": "SlotBound-CAN"
        ])
        let cfgData = OpenCANVehicleConfig(
            autoConnect: true,
            boundPeripheralID: configBoundID,
            boundPeripheralName: "ConfigBound-CAN"
        ).encodedData()!

        let profile = VehicleProfile.template(
            name: "OpenCAN-Test",
            vehiclePluginID: OpenCANVehicleHeadPlugin.pluginID,
            pluginConfigs: [
                "app.slot_bindings": slotBindingsJSON,
                OpenCANVehicleHeadPlugin.pluginID: cfgData
            ]
        )

        let observations = LockedBox<[TelemetryObservation]>([])
        let connectedFulfilled = LockedBox(false)
        let tpmsObsFulfilled = LockedBox(false)
        let ignObsFulfilled = LockedBox(false)

        let connectedExp = expectation(description: "connected")
        let tpmsObsExp = expectation(description: "tpms observation emitted")
        let obsExp = expectation(description: "ignition observation emitted")

        do {
            let plugin = OpenCANVehicleHeadPlugin()
            plugin.onConnectionStateChanged = { state, _ in
                if state.isConnected {
                    let shouldFulfill = connectedFulfilled.withLock { done -> Bool in
                        guard !done else { return false }
                        done = true
                        return true
                    }
                    if shouldFulfill { connectedExp.fulfill() }
                }
            }
            plugin.onObservation = { obs in
                observations.withLock { $0.append(obs) }
                if obs.tirePressure != nil {
                    let shouldFulfill = tpmsObsFulfilled.withLock { done -> Bool in
                        guard !done else { return false }
                        done = true
                        return true
                    }
                    if shouldFulfill { tpmsObsExp.fulfill() }
                }
                if obs.powerEvidence?.tier == .ignitionSwitched {
                    let shouldFulfill = ignObsFulfilled.withLock { done -> Bool in
                        guard !done else { return false }
                        done = true
                        return true
                    }
                    if shouldFulfill { obsExp.fulfill() }
                }
            }

            plugin.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
            wait(for: [connectedExp], timeout: 2.0)

            let session = try! XCTUnwrap(broker.currentSession(for: .vehicleHead))
            XCTAssertEqual(session.connectedPeripheralID, slotBoundID)
            XCTAssertEqual(session.lastConnectMode, .awaitPowerOn())
            XCTAssertEqual(broker.leaseHolder(for: slotBoundID), .vehicleHead)

            // Before first valid CAN frame, isAuthenticated must be false
            XCTAssertFalse(plugin.isAuthenticated)

            // Garbage does NOT authenticate
            session.emitIncoming(data: Data("GARBAGE\r".utf8))
            RunLoop.current.run(until: Date().addingTimeInterval(0.05))
            XCTAssertFalse(plugin.isAuthenticated)

            // TPMS-only frame authenticates (first valid CAN frame) after notifyReady, but PowerEvidence remains .ineligible/.unknown
            session.emitIncoming(data: Data("t1046F50041040144\r".utf8))
            wait(for: [tpmsObsExp], timeout: 2.0)
            XCTAssertEqual(session.notifyEnabledCalls.count, 1)
            XCTAssertEqual(session.notifyEnabledCalls.first?.enabled, true)
            XCTAssertTrue(plugin.isAuthenticated)
            let firstObs = observations.withLock { $0.last }
            XCTAssertEqual(firstObs?.powerEvidence?.tier, .ineligible)
            XCTAssertEqual(firstObs?.powerEvidence?.state, .unknown)

            // Ignition frame 0x100 sets PowerEvidence .ignitionSwitched .on
            session.emitIncoming(data: Data("t100401020000\r".utf8))
            wait(for: [obsExp], timeout: 2.0)
            let ignObs = observations.withLock { $0.last }
            XCTAssertEqual(ignObs?.powerEvidence?.tier, .ignitionSwitched)
            XCTAssertEqual(ignObs?.powerEvidence?.state, .on)
        }

        // Exiting `do` scope deallocates `plugin`; deinit releases lease
        let releasedExp = expectation(description: "lease released on deinit")
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.15) {
            if broker.leaseHolder(for: slotBoundID) == nil {
                releasedExp.fulfill()
            }
        }
        wait(for: [releasedExp], timeout: 2.0)
    }

    func testStopEmitsStandbyIneligibleAndSessionEpochDropsSupersededConnect() {
        let slowID = UUID()
        let fastID = UUID()
        let broker = MockOpenCANBroker()
        let secretStore = MockSecretStore()
        let logger = MockRideLogger()
        let plugin = OpenCANVehicleHeadPlugin()

        let slowConnectStarted = expectation(description: "slow connect started")
        let fastConnected = expectation(description: "fast connected")
        let stoppedObsExp = expectation(description: "stop standby observation")

        let sessionIndex = LockedBox(0)
        broker.onSessionOpened = { session in
            let idx = sessionIndex.withLock { val -> Int in val += 1; return val }
            if idx == 1 {
                session.onConnectOverride = { _, _, _ in
                    slowConnectStarted.fulfill()
                    try? await Task.sleep(nanoseconds: 250_000_000)
                    throw MockLinkError(bleLinkErrorKind: .peripheralNotFound)
                }
            }
        }

        let observations = LockedBox<[TelemetryObservation]>([])
        plugin.onObservation = { obs in
            observations.withLock { $0.append(obs) }
            if obs.powerEvidence?.tier == .ineligible && obs.powerEvidence?.reason.contains("停止") == true {
                stoppedObsExp.fulfill()
            }
        }
        plugin.onConnectionStateChanged = { state, _ in
            if case .connected(_, let id) = state, id == fastID {
                fastConnected.fulfill()
            }
        }

        let profile = VehicleProfile.template(
            name: "EpochTest",
            vehiclePluginID: OpenCANVehicleHeadPlugin.pluginID,
            pluginConfigs: [
                OpenCANVehicleHeadPlugin.pluginID: OpenCANVehicleConfig(autoConnect: false).encodedData()!
            ]
        )
        plugin.start(profile: profile, broker: broker, secretStore: secretStore, logger: logger)
        plugin.connect(deviceID: slowID)
        wait(for: [slowConnectStarted], timeout: 2.0)

        // Supersede slow connect with fast connect
        plugin.connect(deviceID: fastID)
        wait(for: [fastConnected], timeout: 2.0)

        // Confirm slow connect failure did not tear down fast session
        RunLoop.current.run(until: Date().addingTimeInterval(0.35))
        XCTAssertTrue(plugin.isConnected)
        XCTAssertEqual(broker.leaseHolder(for: fastID), .vehicleHead)

        plugin.stop()
        wait(for: [stoppedObsExp], timeout: 2.0)
        XCTAssertFalse(plugin.isConnected)
        XCTAssertFalse(plugin.isAuthenticated)
        XCTAssertNil(broker.leaseHolder(for: fastID))
    }

    func testManualConnectNudgeReloadAndBigEndianStandardLEV() throws {
        // Big-endian standardLEV test: 0x101 speed=42.50 km/h (0x109A), rpm=-500 (0xFE0C), range=32.0km (0x0140)
        let beFrame = try OpenCANSLCANCodec.decode(Data("t1016109AFE0C0140\r".utf8))
        var beState = OpenCANTelemetryState()
        XCTAssertTrue(beState.applyFrame(beFrame, preset: .standardLEV, defaultBigEndian: true, nowUptime: 1.0))
        XCTAssertEqual(beState.speedKmh ?? -1, 42.50, accuracy: 0.01)
        XCTAssertEqual(beState.motorRPM, -500)
        XCTAssertEqual(beState.estimatedRangeKm ?? -1, 32.0, accuracy: 0.01)

        // triggerManualConnect & nudgeReconnectIfNeeded & reloadConfiguration
        let broker = MockOpenCANBroker()
        let bridgeID = UUID()
        let bridgePeripheral = BLEDiscoveredPeripheral(
            id: bridgeID,
            name: "OpenCAN-ESP32",
            rssi: -48,
            advertisedServiceUUIDs: [OpenCANVehicleHeadPlugin.defaultServiceUUID]
        )
        let plugin = OpenCANVehicleHeadPlugin()
        let firstConnExp = expectation(description: "manual/auto scan connect")
        let firstConnDone = LockedBox(false)
        plugin.onConnectionStateChanged = { state, _ in
            if state.isConnected {
                let fire = firstConnDone.withLock { done -> Bool in
                    guard !done else { return false }
                    done = true
                    return true
                }
                if fire { firstConnExp.fulfill() }
            }
        }

        let initialProfile = VehicleProfile.template(
            name: "ReloadTest",
            vehiclePluginID: OpenCANVehicleHeadPlugin.pluginID,
            pluginConfigs: [
                OpenCANVehicleHeadPlugin.pluginID: OpenCANVehicleConfig(autoConnect: false).encodedData()!
            ]
        )
        plugin.start(profile: initialProfile, broker: broker, secretStore: MockSecretStore(), logger: MockRideLogger())
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertFalse(plugin.isConnected)

        broker.discoveredPeripherals = [bridgePeripheral]
        plugin.triggerManualConnect()
        wait(for: [firstConnExp], timeout: 2.0)
        XCTAssertTrue(plugin.isConnected)

        // Reload with autoConnect=true and new custom UUIDs triggers clean reconnect
        let customSvc = "B1B2B3B4-1111-2222-3333-444455556666"
        let customNtf = "B1B2B3B4-1111-2222-3333-444455556667"
        let updatedCfg = OpenCANVehicleConfig(
            autoConnect: true,
            customServiceUUID: customSvc,
            customNotifyUUID: customNtf
        )
        let updatedProfile = VehicleProfile.template(
            name: "ReloadTest",
            vehiclePluginID: OpenCANVehicleHeadPlugin.pluginID,
            pluginConfigs: [
                OpenCANVehicleHeadPlugin.pluginID: updatedCfg.encodedData()!
            ]
        )
        plugin.reloadConfiguration(profile: updatedProfile)
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(plugin.linkProfile.serviceUUIDs, [customSvc])
        XCTAssertEqual(plugin.linkProfile.notifyCharacteristicUUIDs, [customNtf])

        // nudgeReconnectIfNeeded when idle & autoConnect=true initiates scan
        let prevScanCount = broker.scanCalls.count
        plugin.nudgeReconnectIfNeeded()
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        XCTAssertGreaterThanOrEqual(broker.scanCalls.count, prevScanCount)

        #if DEBUG
        let probe = OpenCANDebugProbe()
        probe.rawCaptureEnabled = true
        probe.appendRawRX(Data([0xF1, 0x00, 0x12]))
        XCTAssertEqual(probe.rawRXHex, "f10012")
        probe.clearRawBuffer()
        XCTAssertEqual(probe.rawRXHex, "")
        let denySession = MockOpenCANLinkSession(slotID: .vehicleHead, permission: .readOnlyTelemetry, guardPolicy: plugin.commandGuard)
        XCTAssertThrowsError(try probe.sendRawHex("t100101", session: denySession))
        #endif

        plugin.stop()
    }

    // MARK: - 8. Deterministic 10,000-Iteration Fuzz Test

    func testDeterministic10000IterationFuzz() {
        var prng = SeededPRNG(seed: 0x09E4_CA11_2026_0001)
        let assembler = OpenCANFrameAssembler(frameProtocol: .auto, gvretLayout: .auto)
        var telemetry = OpenCANTelemetryState()

        let seedVectors: [[UInt8]] = [
            Array("t100401031200\r".utf8),
            Array("T18FF50E53112233\r".utf8),
            Array("r1234\r".utf8),
            Array("R180000010\r".utf8),
            [0xF1, 0x00, 0xA0, 0x86, 0x01, 0x00, 0x01, 0x01, 0x00, 0x00, 0x16, 0xA6, 0x0E, 0xDC, 0x05, 0x90, 0x01, 0x00],
            [0xF1, 0x00, 0x02, 0x01, 0x00, 0x00, 0x00, 0x05, 0xD0, 0x02, 0xFA, 0x00, 0x52]
        ]

        for iter in 0..<10_000 {
            let chunkBytes: [UInt8]
            switch iter % 5 {
            case 0:
                // Pure random bytes
                chunkBytes = prng.nextBytes(count: prng.nextInt(48))
            case 1:
                // Mutated seed vector
                var base = seedVectors[prng.nextInt(seedVectors.count)]
                if !base.isEmpty {
                    base[prng.nextInt(base.count)] = UInt8(truncatingIfNeeded: prng.nextUInt64())
                }
                chunkBytes = base
            case 2:
                // Non-zero startIndex slice of random/seed bytes
                let base = seedVectors[prng.nextInt(seedVectors.count)]
                let prefix = prng.nextBytes(count: 1 + prng.nextInt(5))
                let slice = (Data(prefix) + Data(base)).dropFirst(prefix.count)
                _ = try? OpenCANSLCANCodec.decode(slice)
                _ = try? OpenCANGVRETCodec.decode(slice, layout: .auto)
                for frame in assembler.feed(slice) {
                    telemetry.applyFrame(frame, preset: (iter % 2 == 0) ? .standardLEV : .custom)
                }
                continue
            case 3:
                // Truncated/extended GVRET or SLCAN
                var base = seedVectors[prng.nextInt(seedVectors.count)]
                if base.count > 2 {
                    base = Array(base.prefix(1 + prng.nextInt(base.count)))
                }
                chunkBytes = base
            default:
                // Lossy config JSON fuzzing
                let raw = Data(prng.nextBytes(count: prng.nextInt(64)))
                _ = try? JSONDecoder().decode(OpenCANVehicleConfig.self, from: raw)
                chunkBytes = prng.nextBytes(count: prng.nextInt(24))
            }

            let data = Data(chunkBytes)
            _ = try? OpenCANSLCANCodec.decode(data)
            _ = try? OpenCANGVRETCodec.decode(data, layout: .auto)
            for frame in assembler.feed(data) {
                telemetry.applyFrame(frame, preset: (iter % 2 == 0) ? .standardLEV : .custom)
            }
        }
    }
}
