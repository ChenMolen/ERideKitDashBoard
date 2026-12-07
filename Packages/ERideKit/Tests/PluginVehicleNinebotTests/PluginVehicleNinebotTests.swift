import ERideDomain
import Foundation
import XCTest
@testable import PluginVehicleNinebot

// MARK: - Deterministic Offline Mocks (ERideDomain Protocols Only)

private final class MockSecretStore: SecretStoreProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var profileSecrets: [String: Data] = [:]
    private var globalSecrets: [String: Data] = [:]

    private func profileKey(_ profileID: UUID, _ pluginID: String, _ key: String) -> String {
        "\(profileID.uuidString)|\(pluginID)|\(key)"
    }

    func loadProfileSecret(profileID: UUID, pluginID: String, key: String) -> CredentialLoadResult<Data> {
        lock.withLock {
            guard let data = profileSecrets[profileKey(profileID, pluginID, key)] else {
                return .notConfigured
            }
            return .loaded(data)
        }
    }

    func saveProfileSecret(_ data: Data, profileID: UUID, pluginID: String, key: String) throws {
        lock.withLock {
            profileSecrets[profileKey(profileID, pluginID, key)] = data
        }
    }

    func deleteProfileSecret(profileID: UUID, pluginID: String, key: String) throws {
        _ = lock.withLock {
            profileSecrets.removeValue(forKey: profileKey(profileID, pluginID, key))
        }
    }

    func loadGlobalSecret(scope: String, key: String) -> CredentialLoadResult<Data> {
        lock.withLock {
            guard let data = globalSecrets["\(scope)|\(key)"] else { return .notConfigured }
            return .loaded(data)
        }
    }

    func saveGlobalSecret(_ data: Data, scope: String, key: String) throws {
        lock.withLock { globalSecrets["\(scope)|\(key)"] = data }
    }

    func deleteGlobalSecret(scope: String, key: String) throws {
        _ = lock.withLock { globalSecrets.removeValue(forKey: "\(scope)|\(key)") }
    }
}

private final class MockRideLogger: RideLoggerProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private(set) var registeredSecrets: [String] = []
    private(set) var entries: [(category: String, message: String)] = []

    func registerSecret(_ secret: String) {
        guard !secret.isEmpty else { return }
        lock.withLock {
            if !registeredSecrets.contains(secret) {
                registeredSecrets.append(secret)
            }
        }
    }

    func log(_ message: String, category: String) {
        let safe = redact(message)
        lock.withLock {
            entries.append((category, safe))
        }
    }

    func redact(_ text: String) -> String {
        let secrets = lock.withLock { registeredSecrets }
        var output = text
        for secret in secrets where !secret.isEmpty {
            output = output.replacingOccurrences(of: secret, with: "[REDACTED_KEY]", options: [.caseInsensitive])
        }
        return output
    }

    func exportText() -> String {
        lock.withLock {
            entries.map { "[\($0.category)] \($0.message)" }.joined(separator: "\n")
        }
    }
}

private final class MockNinebotLinkSession: BLELinkSessionProtocol, @unchecked Sendable {
    let slotID: BLESlotID
    let permission: BLELinkPermission
    let guardPolicy: any CommandGuardPolicy
    private let lock = NSLock()

    private var _state: BLELinkSessionState = .idle
    private var _connectedPeripheralID: UUID?
    private var _connectedPeripheralName: String?
    private var _discoveredCharacteristics: [String: [String]] = [:]
    private var _lastConnectMode: BLELinkConnectMode?

    private var _onStateChanged: (@Sendable (BLELinkSessionState) -> Void)?
    private var _onCharacteristicsDiscovered: (@Sendable ([String: [String]]) -> Void)?
    private var _onValueReceived: (@Sendable (String, Data) -> Void)?
    private var _onWriteFailure: (@Sendable (String, String) -> Void)?
    private var _onLog: (@Sendable (String) -> Void)?

    private var _onWriteAttempt: (@Sendable (_ wire: Data, _ auditFrame: Data?, _ characteristicUUID: String?, _ session: MockNinebotLinkSession) -> Void)?
    private var _onConnectOverride: (@Sendable (_ peripheralID: UUID, _ session: MockNinebotLinkSession) async throws -> Void)?
    private var _connectDelayNanoseconds: UInt64 = 0
    private var _ignoreConnectCancellation: Bool = false
    private var _autoDiscoverOnConnect: Bool = true
    fileprivate weak var broker: MockNinebotBroker?
    private var _writtenFrames: [(wire: Data, auditFrame: Data?, charUUID: String?)] = []

    var onStateChanged: (@Sendable (BLELinkSessionState) -> Void)? {
        get { lock.withLock { _onStateChanged } }
        set { lock.withLock { _onStateChanged = newValue } }
    }
    var onCharacteristicsDiscovered: (@Sendable ([String: [String]]) -> Void)? {
        get { lock.withLock { _onCharacteristicsDiscovered } }
        set { lock.withLock { _onCharacteristicsDiscovered = newValue } }
    }
    var onValueReceived: (@Sendable (String, Data) -> Void)? {
        get { lock.withLock { _onValueReceived } }
        set { lock.withLock { _onValueReceived = newValue } }
    }
    var onWriteFailure: (@Sendable (String, String) -> Void)? {
        get { lock.withLock { _onWriteFailure } }
        set { lock.withLock { _onWriteFailure = newValue } }
    }
    var onLog: (@Sendable (String) -> Void)? {
        get { lock.withLock { _onLog } }
        set { lock.withLock { _onLog = newValue } }
    }
    var onWriteAttempt: (@Sendable (_ wire: Data, _ auditFrame: Data?, _ characteristicUUID: String?, _ session: MockNinebotLinkSession) -> Void)? {
        get { lock.withLock { _onWriteAttempt } }
        set { lock.withLock { _onWriteAttempt = newValue } }
    }
    var onConnectOverride: (@Sendable (_ peripheralID: UUID, _ session: MockNinebotLinkSession) async throws -> Void)? {
        get { lock.withLock { _onConnectOverride } }
        set { lock.withLock { _onConnectOverride = newValue } }
    }
    var connectDelayNanoseconds: UInt64 {
        get { lock.withLock { _connectDelayNanoseconds } }
        set { lock.withLock { _connectDelayNanoseconds = newValue } }
    }
    var ignoreConnectCancellation: Bool {
        get { lock.withLock { _ignoreConnectCancellation } }
        set { lock.withLock { _ignoreConnectCancellation = newValue } }
    }
    var autoDiscoverOnConnect: Bool {
        get { lock.withLock { _autoDiscoverOnConnect } }
        set { lock.withLock { _autoDiscoverOnConnect = newValue } }
    }
    var writtenFrames: [(wire: Data, auditFrame: Data?, charUUID: String?)] {
        lock.withLock { _writtenFrames }
    }

    var state: BLELinkSessionState { lock.withLock { _state } }
    var connectedPeripheralID: UUID? { lock.withLock { _connectedPeripheralID } }
    var connectedPeripheralName: String? { lock.withLock { _connectedPeripheralName } }
    var discoveredCharacteristics: [String: [String]] { lock.withLock { _discoveredCharacteristics } }
    var lastConnectMode: BLELinkConnectMode? { lock.withLock { _lastConnectMode } }

    init(slotID: BLESlotID, permission: BLELinkPermission, guardPolicy: any CommandGuardPolicy, broker: MockNinebotBroker? = nil) {
        self.slotID = slotID
        self.permission = permission
        self.guardPolicy = guardPolicy
        self.broker = broker
    }

    func connect(peripheralID: UUID) async throws {
        try await connect(peripheralID: peripheralID, mode: .interactive())
    }

    func connect(peripheralID: UUID, mode: BLELinkConnectMode) async throws {
        let (ignoreCancel, delayNs, connectOverride, shouldDiscover) = lock.withLock { () -> (
            Bool,
            UInt64,
            (@Sendable (_ peripheralID: UUID, _ session: MockNinebotLinkSession) async throws -> Void)?,
            Bool
        ) in
            _lastConnectMode = mode
            return (_ignoreConnectCancellation, _connectDelayNanoseconds, _onConnectOverride, _autoDiscoverOnConnect)
        }
        if !ignoreCancel && Task.isCancelled {
            throw CancellationError()
        }
        if let broker, !broker.isCurrentSession(self, for: slotID) {
            throw CancellationError()
        }
        if let broker, !broker.acquireLease(peripheralID: peripheralID, for: slotID) {
            throw NinebotEnc2Error.message("lease_denied")
        }
        if delayNs > 0 {
            try? await Task.sleep(nanoseconds: delayNs)
            if !ignoreCancel && Task.isCancelled {
                broker?.releaseLease(peripheralID: peripheralID, for: slotID)
                throw CancellationError()
            }
        }
        if let connectOverride {
            try await connectOverride(peripheralID, self)
            return
        }
        let chars: [String: [String]] = shouldDiscover ? [
            NinebotTelemetrySession.nordicServiceUUID: [
                NinebotTelemetrySession.nordicWriteUUID,
                NinebotTelemetrySession.nordicNotifyUUID
            ]
        ] : [:]
        let (stateCB, discCB) = lock.withLock { () -> (
            (@Sendable (BLELinkSessionState) -> Void)?,
            (@Sendable ([String: [String]]) -> Void)?
        ) in
            _connectedPeripheralID = peripheralID
            _connectedPeripheralName = "ERideDemo"
            _discoveredCharacteristics = chars
            _state = .connected(peripheralName: "ERideDemo", peripheralID: peripheralID)
            return (_onStateChanged, _onCharacteristicsDiscovered)
        }
        stateCB?(.connected(peripheralName: "ERideDemo", peripheralID: peripheralID))
        if shouldDiscover {
            discCB?(chars)
        }
    }

    func disconnect() {
        let (prevID, stateCB) = lock.withLock { () -> (UUID?, (@Sendable (BLELinkSessionState) -> Void)?) in
            let id = _connectedPeripheralID
            _state = .idle
            _connectedPeripheralID = nil
            return (id, _onStateChanged)
        }
        if let prevID {
            broker?.releaseLease(peripheralID: prevID, for: slotID)
        }
        stateCB?(.idle)
    }

    func write(_ data: Data, auditFrame: Data?, to characteristicUUID: String?) throws {
        if let audit = auditFrame {
            let validation = guardPolicy.validateOutbound(audit, permission: permission)
            if case .rejected(let reason) = validation {
                throw NinebotEnc2Error.message(reason)
            }
        }
        let writeCB = lock.withLock { () -> (@Sendable (_ wire: Data, _ auditFrame: Data?, _ characteristicUUID: String?, _ session: MockNinebotLinkSession) -> Void)? in
            _writtenFrames.append((data, auditFrame, characteristicUUID))
            return _onWriteAttempt
        }
        writeCB?(data, auditFrame, characteristicUUID, self)
    }

    func readValue(characteristicUUID: String) {}
    func setNotifyEnabled(_ enabled: Bool, characteristicUUID: String) {}

    func emitIncoming(characteristicUUID: String = NinebotTelemetrySession.nordicNotifyUUID, data: Data) {
        let cb = lock.withLock { _onValueReceived }
        cb?(characteristicUUID, data)
    }
}

private final class MockNinebotBroker: BLERadioBrokerProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var leases: [UUID: BLESlotID] = [:]
    private var currentSessions: [BLESlotID: MockNinebotLinkSession] = [:]
    private var _openedSessions: [MockNinebotLinkSession] = []
    private var _scanCalls: [(slot: BLESlotID, allowDuplicates: Bool)] = []
    private var _discoveredPeripherals: [BLEDiscoveredPeripheral] = []
    private var _bluetoothAvailable: Bool = true
    private var _bluetoothStateDescription: String = "poweredOn"

    var discoveredPeripherals: [BLEDiscoveredPeripheral] {
        get { lock.withLock { _discoveredPeripherals } }
        set { lock.withLock { _discoveredPeripherals = newValue } }
    }
    var bluetoothAvailable: Bool {
        get { lock.withLock { _bluetoothAvailable } }
        set { lock.withLock { _bluetoothAvailable = newValue } }
    }
    var bluetoothStateDescription: String {
        get { lock.withLock { _bluetoothStateDescription } }
        set { lock.withLock { _bluetoothStateDescription = newValue } }
    }

    var openedSessions: [MockNinebotLinkSession] { lock.withLock { _openedSessions } }
    var scanCalls: [(slot: BLESlotID, allowDuplicates: Bool)] { lock.withLock { _scanCalls } }

    private var _onDiscoveredPeripheralsChanged: (@Sendable ([BLEDiscoveredPeripheral]) -> Void)?
    private var _onBluetoothStateChanged: (@Sendable (Bool, String) -> Void)?
    private var _onSessionOpened: (@Sendable (MockNinebotLinkSession) -> Void)?

    var onDiscoveredPeripheralsChanged: (@Sendable ([BLEDiscoveredPeripheral]) -> Void)? {
        get { lock.withLock { _onDiscoveredPeripheralsChanged } }
        set { lock.withLock { _onDiscoveredPeripheralsChanged = newValue } }
    }
    var onBluetoothStateChanged: (@Sendable (Bool, String) -> Void)? {
        get { lock.withLock { _onBluetoothStateChanged } }
        set { lock.withLock { _onBluetoothStateChanged = newValue } }
    }
    var onSessionOpened: (@Sendable (MockNinebotLinkSession) -> Void)? {
        get { lock.withLock { _onSessionOpened } }
        set { lock.withLock { _onSessionOpened = newValue } }
    }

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
        let session = MockNinebotLinkSession(slotID: slot, permission: permission, guardPolicy: guardPolicy, broker: self)
        let (prior, openedCB) = lock.withLock { () -> (MockNinebotLinkSession?, (@Sendable (MockNinebotLinkSession) -> Void)?) in
            let prev = currentSessions[slot]
            currentSessions[slot] = session
            _openedSessions.append(session)
            return (prev, _onSessionOpened)
        }
        prior?.disconnect()
        openedCB?(session)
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

    func currentSession(for slot: BLESlotID) -> MockNinebotLinkSession? {
        lock.withLock { currentSessions[slot] }
    }

    fileprivate func isCurrentSession(_ session: MockNinebotLinkSession, for slot: BLESlotID) -> Bool {
        lock.withLock { currentSessions[slot] === session }
    }
}

private struct SeededPRNG {
    private var state: UInt64

    init(seed: UInt64) {
        self.state = seed == 0 ? 0x517C_C1B7_2722_0A95 : seed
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

final class PluginVehicleNinebotTests: XCTestCase {
    // MARK: - Migrated Legacy Tests (11)

    func testAES128FIPS197StandardVector() throws {
        let key = try XCTUnwrap(NinebotHex.decode("000102030405060708090a0b0c0d0e0f"))
        let block = try XCTUnwrap(NinebotHex.decode("00112233445566778899aabbccddeeff"))
        let out = NinebotAES128.encryptBlock(key: Array(key), block: Array(block))
        XCTAssertEqual(NinebotHex.encode(Data(out)), "69c4e0d86a7b0430d8cdb78070b4c55a")
    }

    func testEnc2PrecommAndAuthenticatedCTRCBCMACRoundTrip() throws {
        let clientCipher = NinebotEnc2Cipher()
        let vehicleCipher = NinebotEnc2Cipher()

        let key1 = Data("波音747".utf8.suffix(16))
        clientCipher.setKey(key1, nil)
        vehicleCipher.setKey(key1, nil)

        let preReq = NinebotEnc2Frame(dst: 0x04, cmd: 0x5B)
        let (wirePre, s0) = try clientCipher.encrypt(preReq.encode())
        XCTAssertEqual(s0, 0)
        XCTAssertEqual(wirePre.count, 13)

        let wrongCipher = NinebotEnc2Cipher()
        wrongCipher.setKey(Data("WrongName".utf8), nil)
        XCTAssertThrowsError(try wrongCipher.decrypt(wirePre))

        let (decPre, ds0) = try vehicleCipher.decrypt(wirePre)
        XCTAssertEqual(ds0, 0)
        XCTAssertEqual(try NinebotEnc2Frame.decode(decPre), preReq)

        let authParam = try XCTUnwrap(NinebotHex.decode("0102030405060708090a0b0c0d0e0f10"))
        let sn = Data("N2GSA2501A0001".utf8)
        let pwd = try XCTUnwrap(NinebotHex.decode("aabbccddeeff00112233445566778899"))

        try clientCipher.setAuth(authParam)
        try vehicleCipher.setAuth(authParam)
        clientCipher.startSerial()
        vehicleCipher.startSerial()
        clientCipher.setKey(pwd, authParam)
        vehicleCipher.setKey(pwd, authParam)

        let authReq = NinebotEnc2Frame(dst: 0x04, cmd: 0x5D, idx: 0, payload: sn)
        let (wireAuth, s1) = try clientCipher.encrypt(authReq.encode())
        XCTAssertEqual(s1, 2)
        XCTAssertEqual(wireAuth.count, 27)

        var tamperedBytes = Array(wireAuth)
        tamperedBytes[5] ^= 0x01
        XCTAssertThrowsError(try vehicleCipher.decrypt(Data(tamperedBytes)))

        let (decAuth, ds1) = try vehicleCipher.decrypt(wireAuth)
        XCTAssertEqual(ds1, 2)
        XCTAssertEqual(try NinebotEnc2Frame.decode(decAuth), authReq)

        let authAck = NinebotEnc2Frame(src: 0x04, dst: 0x3E, cmd: 0x5D, idx: 1)
        let (wireAck, s2) = try vehicleCipher.encrypt(authAck.encode())
        XCTAssertEqual(s2, 3)
        let (decAck, ds2) = try clientCipher.decrypt(wireAck)
        XCTAssertEqual(ds2, 3)
        XCTAssertEqual(try NinebotEnc2Frame.decode(decAck), authAck)
    }

    func testEnc2AssemblerFragmentationAndGarbageResync() throws {
        let cipher = NinebotEnc2Cipher()
        cipher.setKey(Data("FzPlus".utf8), nil)

        let f1 = try cipher.encrypt(NinebotEnc2Frame(dst: 0x04, cmd: 0x5B).encode()).wire
        let f2 = try cipher.encrypt(NinebotEnc2Frame(dst: 0x04, cmd: 0x5B, payload: Data([0x11, 0x22, 0x33, 0x44, 0x55])).encode()).wire

        var stream = [UInt8]([0xFF, 0x00, 0x5A, 0x99])
        stream.append(contentsOf: f1)
        stream.append(contentsOf: f2)

        let asm = NinebotEnc2Assembler()
        var recovered: [Data] = []
        var offset = 0
        while offset < stream.count {
            let end = min(offset + 7, stream.count)
            recovered.append(contentsOf: asm.feed(Data(stream[offset..<end])))
            offset = end
        }
        XCTAssertEqual(recovered.count, 2)
        XCTAssertEqual(recovered[0], f1)
        XCTAssertEqual(recovered[1], f2)
    }

    func testAdvertisementParserCredentialJSONAndLogRedaction() throws {
        let advRaw = try XCTUnwrap(NinebotHex.decode("1f0f03020321241122334400"))
        let adv = try XCTUnwrap(NinebotAdvInfo.parse(advRaw, rssi: -58))
        XCTAssertEqual(adv.manufacturer, 0x1F0F)
        XCTAssertEqual(adv.version, 3)
        XCTAssertTrue(adv.isV3)
        XCTAssertEqual(adv.model, 0x0321)
        XCTAssertEqual(adv.serial, try XCTUnwrap(NinebotHex.decode("11223344")))

        let adv4E43 = try XCTUnwrap(NinebotHex.decode("4e4301050200"))
        let parsed2 = try XCTUnwrap(NinebotAdvInfo.parse(adv4E43, rssi: -62))
        XCTAssertEqual(parsed2.version, 2)
        XCTAssertEqual(parsed2.model, 0x0105)

        let secretPwd = "11223344556677889900aabbccddeeff"
        let orig = NinebotCredential(
            snHex: "4e32475341",
            pwdHex: secretPwd,
            btName: "ERideDemo",
            authParamHex: "0102030405060708090a0b0c0d0e0f10",
            ident: "",
            advVersion: 3,
            model: 0x0321,
            peripheralUUID: "",
            nusChannel: .nordic,
            bleBoardAddr: 0x04,
            createdAt: Date()
        )
        let parsedCred = try XCTUnwrap(NinebotCredential.parseJSON(orig.exportJSON))
        XCTAssertEqual(parsedCred.pwdHex, secretPwd)
        XCTAssertEqual(parsedCred.btName, "ERideDemo")
        XCTAssertEqual(parsedCred.snHex, "4e32475341")
        XCTAssertEqual(parsedCred.nusChannel, .nordic)
        XCTAssertEqual(parsedCred.bleBoardAddr, 0x04)

        let logger = MockRideLogger()
        logger.registerSecret(secretPwd)
        let redacted = logger.redact("AUTH key pwd=\(secretPwd)")
        XCTAssertFalse(redacted.contains(secretPwd))
        XCTAssertTrue(redacted.contains("[REDACTED_KEY]"))
    }

    func testTFT0x230x71CommandsAndReadRegisterFrames() {
        XCTAssertEqual(NinebotHex.encode(NinebotTFTProjectionCommand.start(.standard).makeFrame().encode()), "5aa5013e23710001")
        XCTAssertEqual(NinebotHex.encode(NinebotTFTProjectionCommand.start(.compatNav).makeFrame().encode()), "5aa5013e23710002")
        XCTAssertEqual(NinebotHex.encode(NinebotTFTProjectionCommand.stop.makeFrame().encode()), "5aa5013e23710000")
        XCTAssertEqual(NinebotHex.encode(NinebotTFTProjectionCommand.keepalive.makeFrame().encode()), "5aa5013e23713001")
        XCTAssertEqual(NinebotHex.encode(NinebotTFTProjectionCommand.ackExit.makeFrame().encode()), "5aa5003e2371ff")

        let table = NinebotRegisterTable.twoWheeler
        XCTAssertEqual(NinebotHex.encode(table.batteryReg.makeReadFrame().encode()), "5aa5013e0101b502")
        XCTAssertEqual(NinebotHex.encode(table.mainPowerReg.makeReadFrame().encode()), "5aa5013e09010302")
        XCTAssertEqual(NinebotHex.encode(table.disStatusReg.makeReadFrame().encode()), "5aa5013e0101b202")
    }

    func testBLEWriteChunkerRespectsNegotiatedMTU() {
        let auth27 = Data(repeating: 0xAA, count: 27)
        let setPwd29 = Data(repeating: 0xBB, count: 29)

        XCTAssertEqual(NinebotBLEWriteChunker.split(auth27, maxWriteLength: 182), [auth27])
        XCTAssertEqual(NinebotBLEWriteChunker.split(setPwd29, maxWriteLength: 244), [setPwd29])

        let split27 = NinebotBLEWriteChunker.split(auth27, maxWriteLength: 20)
        XCTAssertEqual(split27.map(\.count), [20, 7])
        XCTAssertEqual(split27.reduce(Data(), +), auth27)

        let splitFallback = NinebotBLEWriteChunker.split(setPwd29, maxWriteLength: 0)
        XCTAssertEqual(splitFallback.map(\.count), [20, 9])
        XCTAssertEqual(splitFallback.reduce(Data(), +), setPwd29)
    }

    func testEnc2MultiAttemptSetPwdPollingAndAuthRoundTrip() throws {
        let client = NinebotEnc2Cipher()
        let vehicle = NinebotEnc2Cipher()

        let key1 = Data("N9TESTSN000001".utf8)
        let newPwd = try XCTUnwrap(NinebotHex.decode("00112233445566778899aabbccddeeff"))
        let authParam = try XCTUnwrap(NinebotHex.decode("2093fd09b70623581df77d074c9a2741"))
        let sn = Data("N9TESTSN000001".utf8)

        client.setKey(key1, nil)
        vehicle.setKey(key1, nil)
        let (wire5B, s5B) = try client.encrypt(NinebotEnc2Frame(dst: 0x04, cmd: 0x5B).encode())
        XCTAssertEqual(s5B, 0)
        XCTAssertEqual(NinebotHex.encode(wire5B), "5aa500095fdb7d000062ff0000")
        _ = try vehicle.decrypt(wire5B)

        try client.setAuth(authParam)
        try vehicle.setAuth(authParam)
        client.startSerial()
        vehicle.startSerial()

        client.setKey(key1, authParam)
        vehicle.setKey(key1, authParam)

        let (wire5C1, s1) = try client.encrypt(NinebotEnc2Frame(dst: 0x04, cmd: 0x5C, idx: 0, payload: newPwd).encode())
        let (_, s2) = try client.encrypt(NinebotEnc2Frame(dst: 0x04, cmd: 0x5C, idx: 0, payload: newPwd).encode())
        let (wire5C3, s3) = try client.encrypt(NinebotEnc2Frame(dst: 0x04, cmd: 0x5C, idx: 0, payload: newPwd).encode())
        XCTAssertEqual([s1, s2, s3], [2, 3, 4])
        XCTAssertEqual(wire5C1.count, 29)

        let (dec5C3, ds3) = try vehicle.decrypt(wire5C3)
        XCTAssertEqual(ds3, 4)
        XCTAssertEqual(try NinebotEnc2Frame.decode(dec5C3).payload, newPwd)

        let (readyWire, sReady) = try vehicle.encrypt(NinebotEnc2Frame(src: 0x04, dst: 0x3E, cmd: 0x5C, idx: 0).encode())
        XCTAssertEqual(sReady, 5)
        let (decReady, _) = try client.decrypt(readyWire)
        XCTAssertEqual(try NinebotEnc2Frame.decode(decReady).idx, 0)

        let (wire5C4, s4) = try client.encrypt(NinebotEnc2Frame(dst: 0x04, cmd: 0x5C, idx: 0, payload: newPwd).encode())
        XCTAssertEqual(s4, 6)
        _ = try vehicle.decrypt(wire5C4)

        let (ackWire, sAck) = try vehicle.encrypt(NinebotEnc2Frame(src: 0x04, dst: 0x3E, cmd: 0x5C, idx: 1).encode())
        XCTAssertEqual(sAck, 7)
        let (decAck, _) = try client.decrypt(ackWire)
        XCTAssertEqual(try NinebotEnc2Frame.decode(decAck).idx, 1)

        client.setKey(newPwd, authParam)
        vehicle.setKey(newPwd, authParam)
        let (wire5D, s5D) = try client.encrypt(NinebotEnc2Frame(dst: 0x04, cmd: 0x5D, idx: 0, payload: sn).encode())
        XCTAssertEqual(s5D, 8)
        XCTAssertEqual(wire5D.count, 27)
        let (dec5D, _) = try vehicle.decrypt(wire5D)
        XCTAssertEqual(try NinebotEnc2Frame.decode(dec5D).payload, sn)
    }

    func testRegisterReplyCmd0x04DecodingAndMainPowerTransition() {
        let table = NinebotRegisterTable.twoWheeler
        var telemetry = NinebotVehicleTelemetry()
        var lastMainPower: Bool? = false

        let battReply = NinebotEnc2Frame(src: 0x01, dst: 0x3E, cmd: 0x04, idx: 0xB5, payload: Data([86, 0]))
        let r1 = telemetry.applyRegisterReply(battReply, table: table, nowUptime: 10.0, lastKnownMainPowerOn: &lastMainPower)
        XCTAssertEqual(r1.matchedTag, "0x01:0xB5")
        XCTAssertEqual(telemetry.originalBatteryPercent, 86.0)

        let rangeReply = NinebotEnc2Frame(src: 0x01, dst: 0x3E, cmd: 0x04, idx: 0x25, payload: Data([0xE5, 0x01]))
        _ = telemetry.applyRegisterReply(rangeReply, table: table, nowUptime: 10.5, lastKnownMainPowerOn: &lastMainPower)
        XCTAssertEqual(telemetry.remainingRangeKm ?? -1, 48.5, accuracy: 0.01)

        let sentinelReply = NinebotEnc2Frame(src: 0x01, dst: 0x3E, cmd: 0x04, idx: 0x25, payload: Data([0xFF, 0xFF]))
        _ = telemetry.applyRegisterReply(sentinelReply, table: table, nowUptime: 10.6, lastKnownMainPowerOn: &lastMainPower)
        XCTAssertEqual(telemetry.remainingRangeKm ?? -1, 48.5, accuracy: 0.01)

        let speedReply = NinebotEnc2Frame(src: 0x01, dst: 0x3E, cmd: 0x04, idx: 0x26, payload: Data([0xEA, 0x00]))
        _ = telemetry.applyRegisterReply(speedReply, table: table, nowUptime: 10.8, lastKnownMainPowerOn: &lastMainPower)
        XCTAssertEqual(telemetry.referenceDashSpeedKmh ?? -1, 23.4, accuracy: 0.01)

        let powerReply = NinebotEnc2Frame(src: 0x09, dst: 0x3E, cmd: 0x04, idx: 0x03, payload: Data([0x04, 0x00]))
        let rPower = telemetry.applyRegisterReply(powerReply, table: table, nowUptime: 11.0, lastKnownMainPowerOn: &lastMainPower)
        XCTAssertEqual(telemetry.mainPowerOn, true)
        XCTAssertEqual(rPower.mainPowerTransition?.0, false)
        XCTAssertEqual(rPower.mainPowerTransition?.1, true)
    }

    func testTirePressureDecodeAndAlertThresholds() {
        let normalBytes = Data([0x00, 0x00, 130, 120, 70, 65, 0x00, 0x00, 0x00, 0x00])
        let parsed = TirePressureReading.decodeNinebot0x8A(normalBytes)
        XCTAssertNotNil(parsed)
        XCTAssertEqual(parsed?.frontPressureBar ?? 0, 2.4, accuracy: 0.001)
        XCTAssertEqual(parsed?.rearPressureBar ?? 0, 2.6, accuracy: 0.001)
        XCTAssertEqual(parsed?.frontTemperatureC ?? 0, 25.0, accuracy: 0.001)
        XCTAssertEqual(parsed?.rearTemperatureC ?? 0, 30.0, accuracy: 0.001)
        XCTAssertTrue(parsed?.hasSamples == true)
        XCTAssertFalse(parsed?.hasAnyAlert == true)

        let lowBytes = Data([0x00, 0x00, 130, 75, 70, 65, 0x00, 0x00, 0x00, 0x00])
        let low = TirePressureReading.decodeNinebot0x8A(lowBytes)
        XCTAssertTrue(low?.isFrontPressureAlert == true)
        XCTAssertTrue(low?.hasAnyAlert == true)

        let zeroBytes = Data(repeating: 0, count: 10)
        let empty = TirePressureReading.decodeNinebot0x8A(zeroBytes)
        XCTAssertFalse(empty?.hasSamples == true)

        XCTAssertNil(TirePressureReading.decodeNinebot0x8A(Data([1, 2, 3, 4])))
    }

    func testNinebotTelemetryAppliesTPMSRegisterReply() {
        var telemetry = NinebotVehicleTelemetry()
        var lastPower: Bool? = nil
        let frame = NinebotEnc2Frame(
            src: 0x04,
            dst: NinebotEnc2Frame.appAddress,
            cmd: 0x04,
            idx: 0x8A,
            payload: Data([0x00, 0x00, 135, 115, 72, 68, 0x00, 0x00, 0x00, 0x00])
        )
        let outcome = telemetry.applyRegisterReply(
            frame,
            table: .twoWheeler,
            nowUptime: 10.0,
            lastKnownMainPowerOn: &lastPower
        )
        XCTAssertEqual(outcome.matchedTag, "0x04:0x8A")
        XCTAssertEqual(telemetry.tirePressure.frontPressureBar ?? 0, 2.3, accuracy: 0.001)
        XCTAssertEqual(telemetry.tirePressure.rearPressureBar ?? 0, 2.7, accuracy: 0.001)
        XCTAssertEqual(telemetry.tirePressure.frontTemperatureC ?? 0, 28.0, accuracy: 0.001)
        XCTAssertEqual(telemetry.tirePressure.rearTemperatureC ?? 0, 32.0, accuracy: 0.001)
    }

    func testTFTSessionEpochGuardRejectsStaleRetriesAndLateACKs() {
        var guardState = NinebotTFTSessionGuard()

        let epoch1 = guardState.beginStart(mode: .standard)
        XCTAssertEqual(guardState.recordAttempt(epoch: epoch1, mode: .standard), 1)

        guardState.invalidate()
        XCTAssertFalse(guardState.isValidStartEpoch(epoch1, mode: .standard))
        XCTAssertNil(guardState.recordAttempt(epoch: epoch1, mode: .standard))
        XCTAssertNil(guardState.consumeStartAck())

        let epoch2 = guardState.beginStart(mode: .compatNav)
        XCTAssertGreaterThan(epoch2, epoch1)
        XCTAssertEqual(guardState.recordAttempt(epoch: epoch2, mode: .compatNav), 1)
        XCTAssertEqual(guardState.consumeStartAck(), .compatNav)
        XCTAssertNil(guardState.consumeStartAck())
    }

    // MARK: - New Security, Tolerance, Quirk, Slice & Session Isolation Tests

    func testCommandGuardPolicyMatrix() {
        let defaultPolicy = NinebotCommandPolicy()
        let telemetryOnly = NinebotCommandPolicy.telemetryOnly
        let pairingPolicy = NinebotCommandPolicy.pairingSession

        let f5B = NinebotEnc2Frame(dst: 0x04, cmd: 0x5B).encode()
        let f5D = NinebotEnc2Frame(dst: 0x04, cmd: 0x5D, idx: 0, payload: Data("N2GSA2501A0001".utf8)).encode()
        let f01 = NinebotEnc2Frame(dst: 0x01, cmd: 0x01, idx: 0xB5, payload: Data([0x02])).encode()
        let f5C = NinebotEnc2Frame(dst: 0x04, cmd: 0x5C, idx: 0, payload: Data(repeating: 0xAA, count: 16)).encode()
        let fTFT = NinebotTFTProjectionCommand.start(.standard).makeFrame().encode()
        let fOverlay = NinebotNativeOverlayCommand.makeFrame(isLight: true).encode()
        let fSpeedLimitWrite = NinebotEnc2Frame(dst: 0x01, cmd: 0x03, idx: 0x72, payload: Data([0x19, 0x00])).encode()

        // readOnlyTelemetry allows 0x5B, 0x5D, 0x01; rejects TFT, overlay, 0x5C, writes
        XCTAssertTrue(defaultPolicy.validateOutbound(f5B, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertTrue(defaultPolicy.validateOutbound(f5D, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertTrue(defaultPolicy.validateOutbound(f01, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(defaultPolicy.validateOutbound(fTFT, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(defaultPolicy.validateOutbound(fOverlay, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(defaultPolicy.validateOutbound(f5C, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(defaultPolicy.validateOutbound(fSpeedLimitWrite, permission: .readOnlyTelemetry).isAllowed)

        // whitelistedDisplayControl adds 0x23:0x71 and 0x23:0x06 idx=0xF7; still rejects 0x5C and arbitrary writes
        XCTAssertTrue(defaultPolicy.validateOutbound(fTFT, permission: .whitelistedDisplayControl).isAllowed)
        XCTAssertTrue(defaultPolicy.validateOutbound(fOverlay, permission: .whitelistedDisplayControl).isAllowed)
        XCTAssertFalse(defaultPolicy.validateOutbound(f5C, permission: .whitelistedDisplayControl).isAllowed)
        XCTAssertFalse(defaultPolicy.validateOutbound(fSpeedLimitWrite, permission: .whitelistedDisplayControl).isAllowed)

        // defaultPolicy under .explicitUserPairing allows 0x5C only
        XCTAssertTrue(defaultPolicy.validateOutbound(f5C, permission: .explicitUserPairing).isAllowed)
        XCTAssertFalse(defaultPolicy.validateOutbound(f01, permission: .explicitUserPairing).isAllowed)
        XCTAssertFalse(defaultPolicy.validateOutbound(fTFT, permission: .explicitUserPairing).isAllowed)

        // .telemetryOnly rejects 0x5C under ALL permissions
        XCTAssertFalse(telemetryOnly.validateOutbound(f5C, permission: .readOnlyTelemetry).isAllowed)
        XCTAssertFalse(telemetryOnly.validateOutbound(f5C, permission: .whitelistedDisplayControl).isAllowed)
        XCTAssertFalse(telemetryOnly.validateOutbound(f5C, permission: .explicitUserPairing).isAllowed)

        // .pairingSession allows 0x5B, 0x5C, 0x5D under .explicitUserPairing, rejecting 0x01 and display/other writes
        XCTAssertTrue(pairingPolicy.validateOutbound(f5B, permission: .explicitUserPairing).isAllowed)
        XCTAssertTrue(pairingPolicy.validateOutbound(f5C, permission: .explicitUserPairing).isAllowed)
        XCTAssertTrue(pairingPolicy.validateOutbound(f5D, permission: .explicitUserPairing).isAllowed)
        XCTAssertFalse(pairingPolicy.validateOutbound(f01, permission: .explicitUserPairing).isAllowed)
        XCTAssertFalse(pairingPolicy.validateOutbound(fTFT, permission: .explicitUserPairing).isAllowed)
        XCTAssertFalse(pairingPolicy.validateOutbound(fOverlay, permission: .explicitUserPairing).isAllowed)
        XCTAssertFalse(pairingPolicy.validateOutbound(fSpeedLimitWrite, permission: .explicitUserPairing).isAllowed)
    }

    func testUnknownNusChannelDecodesNilWithoutLosingPasswordOrSN() throws {
        let json = """
        {
          "snHex": "4e32475341323530",
          "pwdHex": "aabbccddeeff00112233445566778899",
          "btName": "ERideDemo",
          "authParamHex": "0102030405060708090a0b0c0d0e0f10",
          "nusChannel": "future_v4_channel",
          "bleBoardAddr": 4
        }
        """
        let decoded = try JSONDecoder().decode(NinebotCredential.self, from: Data(json.utf8))
        XCTAssertTrue(decoded.isValid)
        XCTAssertEqual(decoded.pwdHex, "aabbccddeeff00112233445566778899")
        XCTAssertEqual(decoded.snHex, "4e32475341323530")
        XCTAssertEqual(decoded.btName, "ERideDemo")
        XCTAssertNil(decoded.nusChannel)

        // Corrupt JSON in SecretStore returns .corrupted instead of .notConfigured
        let store = MockSecretStore()
        let pid = UUID()
        try store.saveProfileSecret(Data("{corrupt-json".utf8), profileID: pid, pluginID: NinebotTelemetrySession.pluginID, key: NinebotCredentialStorage.secretKey)
        let loadResult = NinebotCredentialStorage.load(profileID: pid, secretStore: store)
        if case .corrupted = loadResult {
            // Expected
        } else {
            XCTFail("Expected .corrupted, got \(loadResult)")
        }
    }

    func testPowerDecodingQuirkAndScooterPresets() {
        let gt3Config = NinebotVehicleConfig.preset(.scooterGT3, powerDecodingMode: .deciWattsSPD)
        XCTAssertEqual(gt3Config.registerTable.vcuBoard, 0x16)
        XCTAssertEqual(gt3Config.registerTable.mainPowerReg.board, 0x16)
        XCTAssertEqual(gt3Config.powerDecodingMode, .deciWattsSPD)

        let legacyConfig = NinebotVehicleConfig.preset(.legacyScooter)
        XCTAssertEqual(legacyConfig.registerTable.bleBoard, 0x21)
        XCTAssertEqual(legacyConfig.registerTable.tirePressureReg.board, 0x21)

        // Test 0.1W SPD quirk (u16 * 0.1W): 12345 -> 1234.5 W
        var telemetrySPD = NinebotVehicleTelemetry()
        var lastPower: Bool? = nil
        let rawSPD: UInt16 = 12345
        let spdFrame = NinebotEnc2Frame(
            src: 0x01,
            dst: 0x3E,
            cmd: 0x04,
            idx: 0xBD,
            payload: Data([UInt8(rawSPD & 0xFF), UInt8(rawSPD >> 8)])
        )
        let resSPD = telemetrySPD.applyRegisterReply(
            spdFrame,
            table: gt3Config.registerTable,
            powerDecodingMode: .deciWattsSPD,
            nowUptime: 10.0,
            lastKnownMainPowerOn: &lastPower
        )
        XCTAssertEqual(resSPD.matchedField, .power)
        XCTAssertEqual(telemetrySPD.powerWatts ?? -1, 1234.5, accuracy: 0.01)

        // 0xFFFF sentinel in SPD mode does not overwrite
        let sentinelSPD = NinebotEnc2Frame(src: 0x01, dst: 0x3E, cmd: 0x04, idx: 0xBD, payload: Data([0xFF, 0xFF]))
        _ = telemetrySPD.applyRegisterReply(sentinelSPD, table: gt3Config.registerTable, powerDecodingMode: .deciWattsSPD, nowUptime: 11.0, lastKnownMainPowerOn: &lastPower)
        XCTAssertEqual(telemetrySPD.powerWatts ?? -1, 1234.5, accuracy: 0.01)

        // Standard mode (i16 * 1W): -450W regen
        var telemetryStd = NinebotVehicleTelemetry()
        let regenRaw = UInt16(bitPattern: Int16(-450))
        let stdFrame = NinebotEnc2Frame(
            src: 0x01,
            dst: 0x3E,
            cmd: 0x04,
            idx: 0xBD,
            payload: Data([UInt8(regenRaw & 0xFF), UInt8(regenRaw >> 8)])
        )
        _ = telemetryStd.applyRegisterReply(stdFrame, table: .twoWheeler, powerDecodingMode: .standardWatts, nowUptime: 12.0, lastKnownMainPowerOn: &lastPower)
        XCTAssertEqual(telemetryStd.powerWatts ?? 0, -450.0, accuracy: 0.01)
    }

    func testNonZeroStartIndexDataSlicesDoNotTrap() throws {
        let frame = NinebotEnc2Frame(src: 0x04, dst: 0x3E, cmd: 0x04, idx: 0x8A, payload: Data([0, 0, 120, 115, 70, 68, 0, 0, 0, 0]))
        let slicedPlain = (Data([0xDE, 0xAD]) + frame.encode()).dropFirst(2)
        XCTAssertNotEqual(slicedPlain.startIndex, 0)
        XCTAssertEqual(try NinebotEnc2Frame.decode(slicedPlain), frame)

        let tpmsSliced = (Data([0xAA, 0xBB]) + frame.payload).dropFirst(2)
        let tpms = try XCTUnwrap(TirePressureReading.decodeNinebot0x8A(tpmsSliced))
        XCTAssertEqual(tpms.frontPressureBar ?? 0, 2.3, accuracy: 0.001)

        let advSliced = (Data([0x11, 0x22]) + Data([0x4E, 0x43, 0x01, 0x05, 0x02, 0x00])).dropFirst(2)
        let adv = try XCTUnwrap(NinebotAdvInfo.parse(advSliced, rssi: -60))
        XCTAssertEqual(adv.model, 0x0105)

        let cipher = NinebotEnc2Cipher()
        cipher.setKey(Data("FzPlus".utf8), nil)
        let (wire, _) = try cipher.encrypt(NinebotEnc2Frame(dst: 0x04, cmd: 0x5B).encode())
        let slicedWire = (Data([0x99, 0x88]) + wire).dropFirst(2)
        let asm = NinebotEnc2Assembler()
        XCTAssertEqual(asm.feed(slicedWire), [wire])

        let vehicleCipher = NinebotEnc2Cipher()
        vehicleCipher.setKey(Data("FzPlus".utf8), nil)
        let (dec, _) = try vehicleCipher.decrypt(slicedWire)
        XCTAssertEqual(try NinebotEnc2Frame.decode(dec).cmd, 0x5B)

        let chunks = NinebotBLEWriteChunker.split(slicedPlain, maxWriteLength: 10)
        XCTAssertEqual(chunks.reduce(Data(), +), Data(slicedPlain))
    }

    func testTelemetrySessionRejects0x5CEmitsPowerEvidenceAndLogsZeroSecrets() async throws {
        let store = MockSecretStore()
        let logger = MockRideLogger()
        let broker = MockNinebotBroker()

        let profileID = UUID()
        let peripheralID = UUID()
        let secretPwd = "aabbccddeeff00112233445566778899"
        let btName = "ERideDemo"
        let authParam = Data((1...16).map { UInt8($0) })
        let snData = Data("N2GSA2501A0001".utf8)
        let snHex = NinebotHex.encode(snData)

        let cred = NinebotCredential(
            snHex: snHex,
            pwdHex: secretPwd,
            btName: btName,
            authParamHex: NinebotHex.encode(authParam),
            peripheralUUID: peripheralID.uuidString,
            nusChannel: .nordic,
            bleBoardAddr: 0x04
        )
        try NinebotCredentialStorage.save(cred, profileID: profileID, secretStore: store)

        var fastTable = NinebotRegisterTable.twoWheeler
        fastTable.disStatusReg.enabled = false
        fastTable.estimatedRangeReg.enabled = false
        fastTable.remainingRangeReg.enabled = false
        fastTable.voltageReg.enabled = false
        fastTable.tirePressureReg.enabled = false

        let nbConfig = NinebotVehicleConfig(
            preset: .twoWheeler,
            registerTable: fastTable,
            tftWakeEnabled: true,
            autoReprojectOnPowerOn: false,
            nativeOverlaySyncEnabled: true,
            preferredChannel: .nordic,
            boundPeripheralID: peripheralID,
            autoConnect: true
        )
        let profile = VehicleProfile.template(
            id: profileID,
            name: "DemoX",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            pluginConfigs: [NinebotTelemetrySession.pluginID: try XCTUnwrap(nbConfig.encodedData())]
        )

        let vehicleCipher = NinebotEnc2Cipher()
        vehicleCipher.setKey(Data(btName.utf8), nil)
        let pwdData = try XCTUnwrap(NinebotHex.decode(secretPwd))

        let queue = DispatchQueue(label: "test.ninebot.vehicle.sim")
        let authSuccessExp = expectation(description: "Authenticated")
        let mainPowerOffExp = expectation(description: "Main power off")
        let mainPowerOnExp = expectation(description: "Main power on")
        let tftActiveExp = expectation(description: "TFT wake active")
        let overlaySentExp = expectation(description: "Native overlay sent")
        let speedYieldExp = expectation(description: "Yields speed/power polling")

        final class SimBox: @unchecked Sendable {
            let lock = NSLock()
            var authDone = false
            var powerReadCount = 0
            var fulfilledAuth = false
            var fulfilledOff = false
            var fulfilledOn = false
            var fulfilledTFT = false
            var fulfilledOverlay = false
            var fulfilledSpeedYield = false
            var sawOverlay = false
            var yieldedPollsAfterYield = 0
            var yieldActive = false
        }
        let sim = SimBox()

        broker.onSessionOpened = { session in
            session.onWriteAttempt = { wire, audit, _, mockSession in
                // Telemetry session MUST never send 0x5C
                if let audit, let f = try? NinebotEnc2Frame.decode(audit) {
                    XCTAssertNotEqual(f.cmd, 0x5C)
                }
                queue.async {
                    do {
                        let (plain, _) = try vehicleCipher.decrypt(wire)
                        let req = try NinebotEnc2Frame.decode(plain)
                        if req.cmd == 0x5B {
                            let reply = NinebotEnc2Frame(src: 0x04, dst: 0x3E, cmd: 0x5B, idx: 0, payload: authParam + snData)
                            let (ackWire, _) = try vehicleCipher.encrypt(reply.encode())
                            try vehicleCipher.setAuth(authParam)
                            vehicleCipher.startSerial()
                            vehicleCipher.setKey(pwdData, authParam)
                            mockSession.emitIncoming(data: ackWire)
                        } else if req.cmd == 0x5D {
                            let reply = NinebotEnc2Frame(src: 0x04, dst: 0x3E, cmd: 0x5D, idx: 1)
                            let (ackWire, _) = try vehicleCipher.encrypt(reply.encode())
                            let shouldFulfillAuth = sim.lock.withLock { () -> Bool in
                                sim.authDone = true
                                guard !sim.fulfilledAuth else { return false }
                                sim.fulfilledAuth = true
                                return true
                            }
                            mockSession.emitIncoming(data: ackWire)
                            if shouldFulfillAuth {
                                authSuccessExp.fulfill()
                            }
                        } else if req.cmd == 0x01 {
                            let shouldFulfillYield = sim.lock.withLock { () -> Bool in
                                guard sim.yieldActive else { return false }
                                XCTAssertNotEqual(req.idx, 0x26, "Reference speed must yield when controller owns speed")
                                XCTAssertNotEqual(req.idx, 0xBD, "Power register must yield when controller owns power")
                                sim.yieldedPollsAfterYield += 1
                                guard sim.yieldedPollsAfterYield >= 2, !sim.fulfilledSpeedYield else { return false }
                                sim.fulfilledSpeedYield = true
                                return true
                            }
                            if shouldFulfillYield {
                                speedYieldExp.fulfill()
                            }
                            if req.dst == 0x09 && req.idx == 0x03 {
                                let count = sim.lock.withLock { () -> Int in
                                    sim.powerReadCount += 1
                                    return sim.powerReadCount
                                }
                                let val: [UInt8] = count == 1 ? [0x00, 0x00] : [0x04, 0x00]
                                let reply = NinebotEnc2Frame(src: 0x09, dst: 0x3E, cmd: 0x04, idx: 0x03, payload: Data(val))
                                let (w, _) = try vehicleCipher.encrypt(reply.encode())
                                mockSession.emitIncoming(data: w)
                            } else {
                                let reply = NinebotEnc2Frame(src: req.dst, dst: 0x3E, cmd: 0x04, idx: req.idx, payload: Data([80, 0]))
                                let (w, _) = try vehicleCipher.encrypt(reply.encode())
                                mockSession.emitIncoming(data: w)
                            }
                        } else if req.cmd == 0x71 && req.idx == 0x00 {
                            let reply = NinebotEnc2Frame(src: 0x23, dst: 0x3E, cmd: 0x71, idx: 0x00, payload: Data([0x01]))
                            let (w, _) = try vehicleCipher.encrypt(reply.encode())
                            mockSession.emitIncoming(data: w)
                        } else if req.cmd == 0x06 && req.idx == 0xF7 {
                            let shouldFulfillOverlay = sim.lock.withLock { () -> Bool in
                                sim.sawOverlay = true
                                guard !sim.fulfilledOverlay else { return false }
                                sim.fulfilledOverlay = true
                                return true
                            }
                            if shouldFulfillOverlay {
                                overlaySentExp.fulfill()
                            }
                        }
                    } catch {
                        XCTFail("Mock vehicle decrypt failed: \(error)")
                    }
                }
            }
        }

        let session = NinebotTelemetrySession(config: nbConfig)
        session.onObservation = { obs in
            if let ev = obs.powerEvidence {
                if ev.tier == .ignitionSwitched && ev.state == .off {
                    let shouldFulfill = sim.lock.withLock { () -> Bool in
                        guard !sim.fulfilledOff else { return false }
                        sim.fulfilledOff = true
                        return true
                    }
                    if shouldFulfill { mainPowerOffExp.fulfill() }
                } else if ev.tier == .ignitionSwitched && ev.state == .on {
                    let shouldFulfill = sim.lock.withLock { () -> Bool in
                        guard !sim.fulfilledOn else { return false }
                        sim.fulfilledOn = true
                        return true
                    }
                    if shouldFulfill { mainPowerOnExp.fulfill() }
                }
            }
        }
        session.onDisplayWakeStateChanged = { state in
            if state.isActive {
                let shouldFulfill = sim.lock.withLock { () -> Bool in
                    guard !sim.fulfilledTFT else { return false }
                    sim.fulfilledTFT = true
                    return true
                }
                if shouldFulfill { tftActiveExp.fulfill() }
            }
        }

        session.start(profile: profile, broker: broker, secretStore: store, logger: logger)
        await fulfillment(of: [authSuccessExp, mainPowerOffExp, mainPowerOnExp], timeout: 8.0)

        // Standby / unknown before main power must never be .ignitionSwitched .on
        session.requestDisplayWake(modeID: "standard", forceIfAuthenticated: true)
        await fulfillment(of: [tftActiveExp], timeout: 3.0)

        session.setNativeOverlayLightAppearance(true)
        await fulfillment(of: [overlaySentExp], timeout: 3.0)

        sim.lock.withLock { sim.yieldActive = true }
        session.fieldOwnershipDidChange(FieldOwnershipMap(owners: [
            .speed: TelemetryOrigin(domain: .controller, pluginID: "controller.lingbo", displayLabel: "凌博"),
            .power: TelemetryOrigin(domain: .controller, pluginID: "controller.lingbo", displayLabel: "凌博")
        ]))
        await fulfillment(of: [speedYieldExp], timeout: 4.0)

        session.stop()

        let exportedLogs = logger.exportText()
        XCTAssertFalse(exportedLogs.contains(secretPwd))
        XCTAssertFalse(exportedLogs.contains(snHex))
        XCTAssertFalse(exportedLogs.contains(NinebotHex.encode(authParam)))
    }

    func testPairingSessionRequiresConfirmationAllows0x5CAndReleasesLease() async throws {
        let store = MockSecretStore()
        let logger = MockRideLogger()
        let broker = MockNinebotBroker()
        let profileID = UUID()
        let peripheralID = UUID()
        let newPwd = try XCTUnwrap(NinebotHex.decode("00112233445566778899aabbccddeeff"))
        let btName = "ERideDemo"
        let authParam = Data((1...16).map { UInt8($0) })
        let snData = Data("N9TESTSN000001".utf8)

        let pairing = NinebotPairingSession(broker: broker, secretStore: store, logger: logger)

        // Must reject when userConfirmed == false
        do {
            _ = try await pairing.pairNewPassword(
                profileID: profileID,
                key1: btName,
                newPwd: newPwd,
                userConfirmed: false,
                onReadyForPButton: {}
            )
            XCTFail("Expected userConfirmed == false to throw")
        } catch {
            // Expected
        }

        let vehicleCipher = NinebotEnc2Cipher()
        vehicleCipher.setKey(Data(btName.utf8), nil)
        let queue = DispatchQueue(label: "test.ninebot.pairing.sim")

        final class PairSimState: @unchecked Sendable {
            var sent5CRound = 0
        }
        let pairState = PairSimState()

        broker.onSessionOpened = { session in
            session.onWriteAttempt = { wire, _, _, mockSession in
                queue.async {
                    do {
                        let (plain, _) = try vehicleCipher.decrypt(wire)
                        let req = try NinebotEnc2Frame.decode(plain)
                        if req.cmd == 0x5B {
                            let reply = NinebotEnc2Frame(src: 0x04, dst: 0x3E, cmd: 0x5B, idx: 0, payload: authParam + snData)
                            let (w, _) = try vehicleCipher.encrypt(reply.encode())
                            try vehicleCipher.setAuth(authParam)
                            vehicleCipher.startSerial()
                            vehicleCipher.setKey(Data(btName.utf8), authParam)
                            mockSession.emitIncoming(data: w)
                        } else if req.cmd == 0x5C {
                            pairState.sent5CRound += 1
                            if pairState.sent5CRound == 1 {
                                let ready = NinebotEnc2Frame(src: 0x04, dst: 0x3E, cmd: 0x5C, idx: 0)
                                let (w, _) = try vehicleCipher.encrypt(ready.encode())
                                mockSession.emitIncoming(data: w)
                            } else {
                                let ack = NinebotEnc2Frame(src: 0x04, dst: 0x3E, cmd: 0x5C, idx: 1)
                                let (w, _) = try vehicleCipher.encrypt(ack.encode())
                                vehicleCipher.setKey(newPwd, authParam)
                                mockSession.emitIncoming(data: w)
                            }
                        } else if req.cmd == 0x5D {
                            let ack = NinebotEnc2Frame(src: 0x04, dst: 0x3E, cmd: 0x5D, idx: 1)
                            let (w, _) = try vehicleCipher.encrypt(ack.encode())
                            mockSession.emitIncoming(data: w)
                        }
                    } catch {
                        XCTFail("Mock pairing vehicle error: \(error)")
                    }
                }
            }
        }

        try await pairing.connect(deviceID: peripheralID, scanName: btName, broker: broker, logger: logger)
        XCTAssertEqual(broker.leaseHolder(for: peripheralID), .vehicleHead)

        final class ReadyFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var _value = false
            var value: Bool {
                get { lock.withLock { _value } }
                set { lock.withLock { _value = newValue } }
            }
        }
        let readyFlag = ReadyFlag()
        let result = try await pairing.pairNewPassword(
            profileID: profileID,
            key1: btName,
            newPwd: newPwd,
            userConfirmed: true,
            pollIntervalSeconds: 0.08,
            overallTimeoutSeconds: 5.0,
            onReadyForPButton: {
                readyFlag.value = true
            }
        )

        XCTAssertTrue(result.ok)
        XCTAssertTrue(readyFlag.value)
        // Give async release() on bleQueue a brief moment to complete
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertNil(broker.leaseHolder(for: peripheralID), "Pairing session must release device lease immediately after completion")

        let loaded = NinebotPairingSession.loadCredential(profileID: profileID, secretStore: store)
        XCTAssertEqual(loaded.value?.pwdHex, NinebotHex.encode(newPwd))

        // JSON import/export via pairing helper
        let exported = NinebotPairingSession.exportCredentialJSON(profileID: profileID, secretStore: store)
        XCTAssertNotNil(exported.value)
        let importedProfileID = UUID()
        let imported = try NinebotPairingSession.importCredentialJSON(
            try XCTUnwrap(exported.value),
            profileID: importedProfileID,
            secretStore: store,
            logger: logger
        )
        XCTAssertEqual(imported.pwdHex, NinebotHex.encode(newPwd))
        XCTAssertFalse(logger.exportText().contains(NinebotHex.encode(newPwd)))
    }

    // MARK: - 10,000-Iteration Parser Fuzz Test

    func testNinebotParser10000IterationFuzzNeverCrashes() {
        var prng = SeededPRNG(seed: 0x4E49_4E45_424F_5431)
        let asm = NinebotEnc2Assembler()
        let cipher = NinebotEnc2Cipher()
        cipher.setKey(Data("FzPlus".utf8), nil)
        let policy = NinebotCommandPolicy()
        var telemetry = NinebotVehicleTelemetry()
        var lastPower: Bool? = nil

        for i in 0..<10_000 {
            let len = prng.nextInt(72)
            var bytes = prng.nextBytes(count: len + 3)
            if i % 4 == 0 && bytes.count >= 5 {
                bytes[2] = 0x5A
                bytes[3] = 0xA5
                bytes[4] = UInt8(prng.nextInt(256))
            }
            let sliced = Data(bytes).dropFirst(prng.nextInt(min(3, bytes.count + 1)))

            _ = try? NinebotEnc2Frame.decode(sliced)
            _ = asm.feed(sliced)
            _ = try? cipher.decrypt(sliced)
            _ = NinebotAdvInfo.parse(sliced, rssi: -60)
            _ = TirePressureReading.decodeNinebot0x8A(sliced)
            _ = NinebotBLEWriteChunker.split(sliced, maxWriteLength: prng.nextInt(32))
            _ = policy.validateOutbound(sliced, permission: .whitelistedDisplayControl)
            _ = policy.validateOutbound(sliced, permission: .explicitUserPairing)

            let synthFrame = NinebotEnc2Frame(
                src: UInt8(prng.nextInt(256)),
                dst: NinebotEnc2Frame.appAddress,
                cmd: [0x01, 0x04, 0x71, 0x06][prng.nextInt(4)],
                idx: UInt8(prng.nextInt(256)),
                payload: sliced
            )
            _ = telemetry.applyRegisterReply(
                synthFrame,
                table: i % 2 == 0 ? .twoWheeler : .scooterGT3,
                powerDecodingMode: i % 3 == 0 ? .deciWattsSPD : .standardWatts,
                nowUptime: Double(i) * 0.1,
                lastKnownMainPowerOn: &lastPower
            )

            if i % 500 == 0 {
                asm.reset()
            }
        }
    }

    // MARK: - Iteration 2 Regression Tests

    func testNinebotEnc2AssemblerNegativeAndExtremeTrailerDoesNotCrash() {
        let asmNeg = NinebotEnc2Assembler(trailer: -10)
        let probe = Data([0x5A, 0xA5, 0x00, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06])
        let negOut = asmNeg.feed(probe)
        XCTAssertEqual(negOut.count, 1)
        XCTAssertEqual(negOut[0].count, 7)

        let asmZero = NinebotEnc2Assembler(trailer: 0)
        let zeroOut = asmZero.feed(probe)
        XCTAssertEqual(zeroOut.count, 1)
        XCTAssertEqual(zeroOut[0].count, 7)

        let asmMax = NinebotEnc2Assembler(trailer: Int.max)
        XCTAssertTrue(asmMax.feed(probe).isEmpty)
    }

    func testReconnectClearsStaleMainPowerOnAndEmitsIneligibleBeforeFreshPoll() async throws {
        let store = MockSecretStore()
        let logger = MockRideLogger()
        let broker = MockNinebotBroker()

        let profileID = UUID()
        let peripheralID = UUID()
        let secretPwd = "aabbccddeeff00112233445566778899"
        let btName = "ERideDemo"
        let authParam = Data((1...16).map { UInt8($0) })
        let snData = Data("N2GSA2501A0001".utf8)
        let pwdData = try XCTUnwrap(NinebotHex.decode(secretPwd))

        let cred = NinebotCredential(
            snHex: NinebotHex.encode(snData),
            pwdHex: secretPwd,
            btName: btName,
            authParamHex: NinebotHex.encode(authParam),
            peripheralUUID: peripheralID.uuidString,
            nusChannel: .nordic,
            bleBoardAddr: 0x04
        )
        try NinebotCredentialStorage.save(cred, profileID: profileID, secretStore: store)

        var fastTable = NinebotRegisterTable.twoWheeler
        fastTable.voltageReg.enabled = false
        fastTable.estimatedRangeReg.enabled = false
        fastTable.remainingRangeReg.enabled = false
        fastTable.disStatusReg.enabled = false
        fastTable.tirePressureReg.enabled = false
        fastTable.referenceSpeedReg.enabled = false
        fastTable.powerReg.enabled = false
        // Only battery (0x01:0xB5) and mainPower (0x09:0x03) enabled so 0x01:0xB5 polls first on reconnect.

        let nbConfig = NinebotVehicleConfig(
            preset: .twoWheeler,
            registerTable: fastTable,
            preferredChannel: .nordic,
            boundPeripheralID: peripheralID,
            autoConnect: true
        )
        let profile = VehicleProfile.template(
            id: profileID,
            name: "DemoX-Reconnect",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            pluginConfigs: [NinebotTelemetrySession.pluginID: try XCTUnwrap(nbConfig.encodedData())]
        )

        final class ReconnectSim: @unchecked Sendable {
            let lock = NSLock()
            var vehicleCipher = NinebotEnc2Cipher()
            var sessionCount = 0
            var currentMockSession: MockNinebotLinkSession?
            var vehicleMainPowerOn = true
            var reconnectAuthenticated = false
            var reconnectEarlyBatteryObservations: [TelemetryObservation] = []
            var sawPowerOffAfterReconnect = false
            var fulfilledFirstOn = false
            var fulfilledReconnectOff = false
        }
        let sim = ReconnectSim()
        sim.vehicleCipher.setKey(Data(btName.utf8), nil)

        let queue = DispatchQueue(label: "test.ninebot.reconnect.sim")
        let firstOnExp = expectation(description: "First connection reports mainPowerOn == true")
        let reconnectOffExp = expectation(description: "Reconnected session reports mainPowerOn == false after 0x09:0x03")

        broker.onSessionOpened = { mockSession in
            queue.async {
                sim.lock.withLock {
                    sim.sessionCount += 1
                    sim.currentMockSession = mockSession
                    sim.vehicleCipher = NinebotEnc2Cipher()
                    sim.vehicleCipher.setKey(Data(btName.utf8), nil)
                }
            }
            mockSession.onWriteAttempt = { wire, _, _, activeMock in
                queue.async {
                    do {
                        let (plain, _) = try sim.lock.withLock { try sim.vehicleCipher.decrypt(wire) }
                        let req = try NinebotEnc2Frame.decode(plain)
                        if req.cmd == 0x5B {
                            let reply = NinebotEnc2Frame(src: 0x04, dst: 0x3E, cmd: 0x5B, idx: 0, payload: authParam + snData)
                            let w = try sim.lock.withLock {
                                let encrypted = try sim.vehicleCipher.encrypt(reply.encode()).wire
                                try sim.vehicleCipher.setAuth(authParam)
                                sim.vehicleCipher.startSerial()
                                sim.vehicleCipher.setKey(pwdData, authParam)
                                return encrypted
                            }
                            activeMock.emitIncoming(data: w)
                        } else if req.cmd == 0x5D {
                            let reply = NinebotEnc2Frame(src: 0x04, dst: 0x3E, cmd: 0x5D, idx: 1)
                            let w = try sim.lock.withLock { try sim.vehicleCipher.encrypt(reply.encode()).wire }
                            let count = sim.lock.withLock { sim.sessionCount }
                            if count >= 2 {
                                sim.lock.withLock { sim.reconnectAuthenticated = true }
                            }
                            activeMock.emitIncoming(data: w)
                        } else if req.cmd == 0x01 {
                            let payload: Data
                            if req.dst == 0x09 && req.idx == 0x03 {
                                let isOn = sim.lock.withLock { sim.vehicleMainPowerOn }
                                payload = isOn ? Data([0x04, 0x00]) : Data([0x00, 0x00])
                            } else {
                                payload = Data([85, 0])
                            }
                            let reply = NinebotEnc2Frame(src: req.dst, dst: 0x3E, cmd: 0x04, idx: req.idx, payload: payload)
                            let w = try sim.lock.withLock { try sim.vehicleCipher.encrypt(reply.encode()).wire }
                            activeMock.emitIncoming(data: w)
                        }
                    } catch {
                        XCTFail("Reconnect sim decrypt failed: \(error)")
                    }
                }
            }
        }

        let session = NinebotTelemetrySession(config: nbConfig)
        session.onObservation = { obs in
            let isReconnected = sim.lock.withLock { sim.reconnectAuthenticated }
            if !isReconnected {
                if obs.powerEvidence?.tier == .ignitionSwitched && obs.powerEvidence?.state == .on {
                    let shouldFulfill = sim.lock.withLock { () -> Bool in
                        if sim.fulfilledFirstOn { return false }
                        sim.fulfilledFirstOn = true
                        return true
                    }
                    if shouldFulfill { firstOnExp.fulfill() }
                }
            } else {
                if obs.batteryPercent != nil && obs.vehicleMainPowerOn == nil {
                    sim.lock.withLock { sim.reconnectEarlyBatteryObservations.append(obs) }
                }
                if obs.powerEvidence?.tier == .ignitionSwitched && obs.powerEvidence?.state == .off {
                    let shouldFulfill = sim.lock.withLock { () -> Bool in
                        if sim.fulfilledReconnectOff { return false }
                        sim.fulfilledReconnectOff = true
                        sim.sawPowerOffAfterReconnect = true
                        return true
                    }
                    if shouldFulfill { reconnectOffExp.fulfill() }
                }
                // Must NEVER emit .ignitionSwitched .on after reconnect when 0x09:0x03 == 0
                if obs.powerEvidence?.tier == .ignitionSwitched && obs.powerEvidence?.state == .on {
                    XCTFail("Stale mainPowerOn=.on emitted on reconnected session before fresh 0x09:0x03!")
                }
            }
        }

        session.start(profile: profile, broker: broker, secretStore: store, logger: logger)
        await fulfillment(of: [firstOnExp], timeout: 6.0)

        // Flip vehicle power off and simulate link drop
        let firstMockSession = sim.lock.withLock { () -> MockNinebotLinkSession? in
            sim.vehicleMainPowerOn = false
            return sim.currentMockSession
        }
        firstMockSession?.onStateChanged?(.failed(reason: "link drop"))

        await fulfillment(of: [reconnectOffExp], timeout: 8.0)

        let earlyObs = sim.lock.withLock { sim.reconnectEarlyBatteryObservations }
        XCTAssertFalse(earlyObs.isEmpty, "Expected early 0x01:0xB5 battery observation on reconnected session before 0x09:0x03")
        for obs in earlyObs {
            XCTAssertEqual(obs.powerEvidence?.tier, .ineligible)
            XCTAssertEqual(obs.powerEvidence?.state, .unknown)
        }
        XCTAssertTrue(sim.lock.withLock { sim.sawPowerOffAfterReconnect })
        session.stop()
    }

    func testTelemetryAndPairingDeinitReleasesLeaseWithoutExplicitStop() async throws {
        let broker = MockNinebotBroker()
        let store = MockSecretStore()
        let logger = MockRideLogger()

        let pairingPID = UUID()
        do {
            let pairing = NinebotPairingSession(broker: broker, secretStore: store, logger: logger)
            try await pairing.connect(deviceID: pairingPID, scanName: "ERideDemo", broker: broker, logger: logger)
            XCTAssertEqual(broker.leaseHolder(for: pairingPID), .vehicleHead)
            // Drop `pairing` without calling `release()`
        }
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertNil(broker.leaseHolder(for: pairingPID), "NinebotPairingSession.deinit must release broker lease")

        let telemetryPID = UUID()
        let profileID = UUID()
        let cred = NinebotCredential(
            snHex: NinebotHex.encode(Data("N2GSA2501A0001".utf8)),
            pwdHex: "aabbccddeeff00112233445566778899",
            btName: "ERideDemo",
            authParamHex: "0102030405060708090a0b0c0d0e0f10",
            peripheralUUID: telemetryPID.uuidString,
            nusChannel: .nordic,
            bleBoardAddr: 0x04
        )
        try NinebotCredentialStorage.save(cred, profileID: profileID, secretStore: store)
        let nbConfig = NinebotVehicleConfig(boundPeripheralID: telemetryPID, autoConnect: true)
        let profile = VehicleProfile.template(
            id: profileID,
            name: "DeinitTest",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            pluginConfigs: [NinebotTelemetrySession.pluginID: try XCTUnwrap(nbConfig.encodedData())]
        )

        let sessionOpenedExp = expectation(description: "Telemetry session leased peripheral")
        broker.onSessionOpened = { _ in
            sessionOpenedExp.fulfill()
        }

        func startAndDropSession() async {
            let session = NinebotTelemetrySession(config: nbConfig)
            session.start(profile: profile, broker: broker, secretStore: store, logger: logger)
            await fulfillment(of: [sessionOpenedExp], timeout: 3.0)
            XCTAssertEqual(broker.leaseHolder(for: telemetryPID), .vehicleHead)
            // Drop `session` without calling `stop()`
        }
        await startAndDropSession()
        try? await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertNil(broker.leaseHolder(for: telemetryPID), "NinebotTelemetrySession.deinit must release broker lease")
    }

    // MARK: - Iteration 3 Regression Tests

    func testSupersededSlowConnectFailureDoesNotTearDownHealthyReplacementSession() async throws {
        let store = MockSecretStore()
        let logger = MockRideLogger()
        let broker = MockNinebotBroker()

        let profileID = UUID()
        let id1 = UUID()
        let id2 = UUID()
        let secretPwd = "aabbccddeeff00112233445566778899"
        let btName = "ERideDemo"
        let authParam = Data((1...16).map { UInt8($0) })
        let snData = Data("N2GSA2501A0001".utf8)
        let pwdData = try XCTUnwrap(NinebotHex.decode(secretPwd))

        let cred = NinebotCredential(
            snHex: NinebotHex.encode(snData),
            pwdHex: secretPwd,
            btName: btName,
            authParamHex: NinebotHex.encode(authParam),
            peripheralUUID: id1.uuidString,
            nusChannel: .nordic,
            bleBoardAddr: 0x04
        )
        try NinebotCredentialStorage.save(cred, profileID: profileID, secretStore: store)

        let nbConfig = NinebotVehicleConfig(
            preset: .twoWheeler,
            preferredChannel: .nordic,
            autoConnect: false
        )
        let profile = VehicleProfile.template(
            id: profileID,
            name: "DemoX-EpochRace",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            pluginConfigs: [NinebotTelemetrySession.pluginID: try XCTUnwrap(nbConfig.encodedData())]
        )

        final class EpochSim: @unchecked Sendable {
            let lock = NSLock()
            var sessionOpenCount = 0
            var vehicleCipher = NinebotEnc2Cipher()
            var fulfilledID1Threw = false
            var fulfilledID2Auth = false
        }
        let sim = EpochSim()
        let queue = DispatchQueue(label: "test.ninebot.epoch.race.sim")
        let id1ThrewExp = expectation(description: "Superseded slow connect #1 threw error")
        let id2AuthedExp = expectation(description: "Replacement connect #2 completed Enc2 authentication")

        broker.onSessionOpened = { mockSession in
            let openIndex = sim.lock.withLock { () -> Int in
                sim.sessionOpenCount += 1
                if sim.sessionOpenCount == 2 {
                    sim.vehicleCipher = NinebotEnc2Cipher()
                    sim.vehicleCipher.setKey(Data(btName.utf8), nil)
                }
                return sim.sessionOpenCount
            }

            if openIndex == 1 {
                mockSession.onConnectOverride = { _, _ in
                    try? await Task.sleep(nanoseconds: 650_000_000)
                    let shouldFulfill = sim.lock.withLock { () -> Bool in
                        guard !sim.fulfilledID1Threw else { return false }
                        sim.fulfilledID1Threw = true
                        return true
                    }
                    if shouldFulfill {
                        id1ThrewExp.fulfill()
                    }
                    throw NinebotEnc2Error.message("Simulated slow connect failure")
                }
            } else {
                mockSession.onWriteAttempt = { wire, _, _, activeMock in
                    queue.async {
                        do {
                            let (plain, _) = try sim.lock.withLock { try sim.vehicleCipher.decrypt(wire) }
                            let req = try NinebotEnc2Frame.decode(plain)
                            if req.cmd == 0x5B {
                                let reply = NinebotEnc2Frame(src: 0x04, dst: 0x3E, cmd: 0x5B, idx: 0, payload: authParam + snData)
                                let w = try sim.lock.withLock {
                                    let encrypted = try sim.vehicleCipher.encrypt(reply.encode()).wire
                                    try sim.vehicleCipher.setAuth(authParam)
                                    sim.vehicleCipher.startSerial()
                                    sim.vehicleCipher.setKey(pwdData, authParam)
                                    return encrypted
                                }
                                activeMock.emitIncoming(data: w)
                            } else if req.cmd == 0x5D {
                                let reply = NinebotEnc2Frame(src: 0x04, dst: 0x3E, cmd: 0x5D, idx: 1)
                                let w = try sim.lock.withLock { try sim.vehicleCipher.encrypt(reply.encode()).wire }
                                activeMock.emitIncoming(data: w)
                            }
                        } catch {
                            XCTFail("Replacement session cipher error: \(error)")
                        }
                    }
                }
            }
        }

        let session = NinebotTelemetrySession(config: nbConfig)
        session.onConnectionStateChanged = { state, _ in
            if case .connected(_, let pid) = state, pid == id2, session.isAuthenticated {
                let shouldFulfill = sim.lock.withLock { () -> Bool in
                    guard !sim.fulfilledID2Auth else { return false }
                    sim.fulfilledID2Auth = true
                    return true
                }
                if shouldFulfill {
                    id2AuthedExp.fulfill()
                }
            }
        }

        session.start(profile: profile, broker: broker, secretStore: store, logger: logger)
        session.connect(deviceID: id1)
        try await Task.sleep(nanoseconds: 50_000_000)
        session.connect(deviceID: id2)

        await fulfillment(of: [id2AuthedExp, id1ThrewExp], timeout: 6.0)
        // Allow superseded catch handler's bleQueue.async block to execute
        try await Task.sleep(nanoseconds: 120_000_000)

        XCTAssertTrue(session.isConnected, "Healthy session #2 must remain connected after superseded #1 throws")
        XCTAssertTrue(session.isAuthenticated, "Healthy session #2 must remain authenticated after superseded #1 throws")
        XCTAssertEqual(broker.leaseHolder(for: id2), .vehicleHead)
        XCTAssertNil(broker.leaseHolder(for: id1))
        XCTAssertFalse(session.statusText.contains("重连中"), "Status must not switch to reconnecting: \(session.statusText)")
        session.stop()
    }

    func testNinebotTelemetrySessionConnectThenImmediateStopNeverLeaksLeaseOrZombieSession() async throws {
        let store = MockSecretStore()
        let logger = MockRideLogger()
        let broker = MockNinebotBroker()
        let profileID = UUID()
        let pid = UUID()
        let cred = NinebotCredential(
            snHex: NinebotHex.encode(Data("N2GSA2501A0001".utf8)),
            pwdHex: "aabbccddeeff00112233445566778899",
            btName: "ERideDemo",
            authParamHex: "0102030405060708090a0b0c0d0e0f10",
            peripheralUUID: pid.uuidString,
            nusChannel: .nordic,
            bleBoardAddr: 0x04
        )
        try NinebotCredentialStorage.save(cred, profileID: profileID, secretStore: store)

        let nbConfig = NinebotVehicleConfig(preset: .twoWheeler, preferredChannel: .nordic, autoConnect: false)
        let profile = VehicleProfile.template(
            id: profileID,
            name: "RaceTest",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            pluginConfigs: [NinebotTelemetrySession.pluginID: try XCTUnwrap(nbConfig.encodedData())]
        )

        let session = NinebotTelemetrySession(config: nbConfig)
        for _ in 0..<10 {
            session.start(profile: profile, broker: broker, secretStore: store, logger: logger)
            session.connect(deviceID: pid)
            session.stop()
            try await Task.sleep(nanoseconds: 60_000_000)

            XCTAssertFalse(session.isConnected)
            XCTAssertNil(broker.leaseHolder(for: pid))
            XCTAssertNil(broker.currentSession(for: .vehicleHead))
            XCTAssertNotEqual(broker.openedSessions.last?.state.isConnected, true)
        }
    }

    func testNinebotPairingSessionStaleStatusDuringGattPollCleansUpSessionAndLease() async throws {
        let store = MockSecretStore()
        let logger = MockRideLogger()
        let broker = MockNinebotBroker()
        let pid = UUID()

        let pairing = NinebotPairingSession(broker: broker, secretStore: store, logger: logger)
        broker.onSessionOpened = { mockSession in
            mockSession.autoDiscoverOnConnect = false
            mockSession.onConnectOverride = { targetID, s in
                // Simulate connected link without characteristics yet, then trigger release() during GATT polling
                s.onStateChanged?(.connected(peripheralName: "ERideDemo", peripheralID: targetID))
                Task {
                    try? await Task.sleep(nanoseconds: 30_000_000)
                    pairing.release()
                }
            }
        }

        do {
            try await pairing.connect(deviceID: pid, scanName: "ERideDemo", broker: broker, logger: logger)
            XCTFail("Expected released pairing session to throw reset error")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("配对会话已重置"))
        }
        try await Task.sleep(nanoseconds: 60_000_000)
        XCTAssertNil(broker.leaseHolder(for: pid))
        XCTAssertNil(broker.currentSession(for: .vehicleHead))
        XCTAssertNotEqual(broker.openedSessions.last?.state.isConnected, true)
    }

    func testNinebotPairingSessionConnectVsReleaseStress100IterationsNeverLeaksLease() async throws {
        let store = MockSecretStore()
        let logger = MockRideLogger()

        for iter in 0..<100 {
            let broker = MockNinebotBroker()
            let pid = UUID()
            let pairing = NinebotPairingSession(broker: broker, secretStore: store, logger: logger)

            broker.onSessionOpened = { mockSession in
                mockSession.autoDiscoverOnConnect = true
                mockSession.connectDelayNanoseconds = 2_000_000
                // Alternate between cooperative cancellation and uncooperative connect completion
                mockSession.ignoreConnectCancellation = (iter % 2 == 1)
            }

            await withTaskGroup(of: Void.self) { group in
                group.addTask {
                    try? await pairing.connect(deviceID: pid, scanName: "ERideDemo", broker: broker, logger: logger)
                }
                group.addTask {
                    let delayNs = UInt64((iter % 5) * 500_000)
                    if delayNs > 0 {
                        try? await Task.sleep(nanoseconds: delayNs)
                    }
                    pairing.release()
                }
            }

            // Ensure release()'s async bleQueue work has drained
            try? await Task.sleep(nanoseconds: 20_000_000)

            XCTAssertNil(
                broker.leaseHolder(for: pid),
                "Iteration \(iter): NinebotPairingSession leaked BLE lease"
            )
            XCTAssertNil(
                broker.currentSession(for: .vehicleHead),
                "Iteration \(iter): NinebotPairingSession left active session in broker"
            )
            XCTAssertNotEqual(
                broker.openedSessions.last?.state.isConnected,
                true,
                "Iteration \(iter): NinebotPairingSession left zombie session connected"
            )
        }
    }

    func testRequestDisplaySleepDuringWakingCancels0x230x71Retries() async throws {
        let store = MockSecretStore()
        let logger = MockRideLogger()
        let broker = MockNinebotBroker()

        let profileID = UUID()
        let peripheralID = UUID()
        let secretPwd = "aabbccddeeff00112233445566778899"
        let btName = "ERideDemo"
        let authParam = Data((1...16).map { UInt8($0) })
        let snData = Data("N2GSA2501A0001".utf8)
        let pwdData = try XCTUnwrap(NinebotHex.decode(secretPwd))

        let cred = NinebotCredential(
            snHex: NinebotHex.encode(snData),
            pwdHex: secretPwd,
            btName: btName,
            authParamHex: NinebotHex.encode(authParam),
            peripheralUUID: peripheralID.uuidString,
            nusChannel: .nordic,
            bleBoardAddr: 0x04
        )
        try NinebotCredentialStorage.save(cred, profileID: profileID, secretStore: store)

        var fastTable = NinebotRegisterTable.twoWheeler
        fastTable.batteryReg.enabled = false
        fastTable.voltageReg.enabled = false
        fastTable.estimatedRangeReg.enabled = false
        fastTable.remainingRangeReg.enabled = false
        fastTable.disStatusReg.enabled = false
        fastTable.tirePressureReg.enabled = false
        fastTable.referenceSpeedReg.enabled = false
        fastTable.powerReg.enabled = false
        fastTable.mainPowerReg.enabled = false

        let nbConfig = NinebotVehicleConfig(
            preset: .twoWheeler,
            registerTable: fastTable,
            tftWakeEnabled: true,
            autoReprojectOnPowerOn: false,
            preferredChannel: .nordic,
            boundPeripheralID: peripheralID,
            autoConnect: true
        )
        let profile = VehicleProfile.template(
            id: profileID,
            name: "DemoX-WakingSleep",
            vehiclePluginID: NinebotTelemetrySession.pluginID,
            pluginConfigs: [NinebotTelemetrySession.pluginID: try XCTUnwrap(nbConfig.encodedData())]
        )

        final class WakeSim: @unchecked Sendable {
            let lock = NSLock()
            var vehicleCipher = NinebotEnc2Cipher()
            var tftStartWrites = 0
            var tftStopWrites = 0
            var fulfilledAuth = false
            var fulfilledWaking = false
            var fulfilledStartWrite = false
            var fulfilledStopWrite = false
        }
        let sim = WakeSim()
        sim.vehicleCipher.setKey(Data(btName.utf8), nil)

        let queue = DispatchQueue(label: "test.ninebot.waking.sleep")
        let authExp = expectation(description: "Authenticated")
        let wakingExp = expectation(description: "Entered waking state")
        let startWriteExp = expectation(description: "Sent initial 0x23:0x71 start frame")
        let stopWriteExp = expectation(description: "Sent 0x23:0x71 stop frame")

        broker.onSessionOpened = { mockSession in
            mockSession.onWriteAttempt = { wire, audit, _, activeMock in
                queue.async {
                    do {
                        let (plain, _) = try sim.lock.withLock { try sim.vehicleCipher.decrypt(wire) }
                        let req = try NinebotEnc2Frame.decode(plain)
                        if req.cmd == 0x5B {
                            let reply = NinebotEnc2Frame(src: 0x04, dst: 0x3E, cmd: 0x5B, idx: 0, payload: authParam + snData)
                            let w = try sim.lock.withLock {
                                let encrypted = try sim.vehicleCipher.encrypt(reply.encode()).wire
                                try sim.vehicleCipher.setAuth(authParam)
                                sim.vehicleCipher.startSerial()
                                sim.vehicleCipher.setKey(pwdData, authParam)
                                return encrypted
                            }
                            activeMock.emitIncoming(data: w)
                        } else if req.cmd == 0x5D {
                            let reply = NinebotEnc2Frame(src: 0x04, dst: 0x3E, cmd: 0x5D, idx: 1)
                            let w = try sim.lock.withLock { try sim.vehicleCipher.encrypt(reply.encode()).wire }
                            activeMock.emitIncoming(data: w)
                        } else if req.cmd == 0x71 && req.idx == 0x00 {
                            // Deliberately withhold 0x71 ACK so session stays in .waking
                            let payloadBytes = Array(audit.map { Array($0) } ?? Array(req.encode()))
                            let valByte = payloadBytes.last ?? 0
                            if valByte == 0x01 || valByte == 0x02 {
                                let shouldFulfill = sim.lock.withLock { () -> Bool in
                                    sim.tftStartWrites += 1
                                    guard !sim.fulfilledStartWrite else { return false }
                                    sim.fulfilledStartWrite = true
                                    return true
                                }
                                if shouldFulfill { startWriteExp.fulfill() }
                            } else if valByte == 0x00 {
                                let shouldFulfill = sim.lock.withLock { () -> Bool in
                                    sim.tftStopWrites += 1
                                    guard !sim.fulfilledStopWrite else { return false }
                                    sim.fulfilledStopWrite = true
                                    return true
                                }
                                if shouldFulfill { stopWriteExp.fulfill() }
                            }
                        }
                    } catch {
                        XCTFail("Waking sleep sim error: \(error)")
                    }
                }
            }
        }

        let session = NinebotTelemetrySession(config: nbConfig)
        session.onConnectionStateChanged = { state, _ in
            if case .connected = state, session.isAuthenticated {
                let shouldFulfill = sim.lock.withLock { () -> Bool in
                    guard !sim.fulfilledAuth else { return false }
                    sim.fulfilledAuth = true
                    return true
                }
                if shouldFulfill { authExp.fulfill() }
            }
        }
        session.onDisplayWakeStateChanged = { state in
            if case .waking = state {
                let shouldFulfill = sim.lock.withLock { () -> Bool in
                    guard !sim.fulfilledWaking else { return false }
                    sim.fulfilledWaking = true
                    return true
                }
                if shouldFulfill { wakingExp.fulfill() }
            }
        }

        session.start(profile: profile, broker: broker, secretStore: store, logger: logger)
        await fulfillment(of: [authExp], timeout: 5.0)

        session.requestDisplayWake(modeID: "standard", forceIfAuthenticated: true)
        await fulfillment(of: [wakingExp, startWriteExp], timeout: 3.0)

        let wakeState = session.displayWakeState
        XCTAssertFalse(wakeState.isActive)
        XCTAssertTrue(wakeState.isActiveOrWaking)

        // Calling requestDisplaySleep during .waking must send stop & cancel 2.5s retries
        session.requestDisplaySleep()
        await fulfillment(of: [stopWriteExp], timeout: 3.0)
        XCTAssertEqual(session.displayWakeState, .standby)

        try await Task.sleep(nanoseconds: 2_750_000_000)

        let counts = sim.lock.withLock { (sim.tftStartWrites, sim.tftStopWrites) }
        XCTAssertEqual(counts.0, 1, "Zero further 0x23:0x71 start retries may fire after requestDisplaySleep()")
        XCTAssertEqual(counts.1, 1)
        session.stop()
    }

    func testAutoConnectScanDisablesDuplicatesUsesAwaitPowerOnAndManualConnectWorksWhenAutoConnectOff() async throws {
        struct ClassifiedNinebotError: BLELinkErrorClassifiable, LocalizedError {
            let bleLinkErrorKind: BLELinkErrorKind
            var errorDescription: String? { "classified_\(bleLinkErrorKind)" }
        }

        final class OnceBox: @unchecked Sendable {
            private let lock = NSLock()
            private var done = false
            func tryFire() -> Bool {
                lock.withLock {
                    guard !done else { return false }
                    done = true
                    return true
                }
            }
        }

        let store = MockSecretStore()
        let logger = MockRideLogger()
        let profileID = UUID()
        let boundID = UUID()

        // 1. Bound peripheral auto-connect uses .awaitPowerOn and falls back to allowDuplicates == false scan on .peripheralNotFound
        let cred = NinebotCredential(
            snHex: "333644424A323630334A30323330",
            pwdHex: "00112233445566778899aabbccddeeff",
            btName: "ERideDemo",
            authParamHex: "0102030405060708090a0b0c0d0e0f10",
            ident: "ERideDemo",
            peripheralUUID: boundID.uuidString
        )
        try NinebotCredentialStorage.save(cred, profileID: profileID, secretStore: store)

        var nbConfig = NinebotVehicleConfig(boundPeripheralID: boundID, autoConnect: true)
        var profile = VehicleProfile(id: profileID, name: "NB-Test", vehiclePluginID: NinebotTelemetrySession.pluginID)
        profile.pluginConfigs[NinebotTelemetrySession.pluginID] = nbConfig.encodedData()

        let broker1 = MockNinebotBroker()
        let scanFallbackExp = expectation(description: "Ninebot falls back to allowDuplicates=false scan")
        let scanOnce = OnceBox()

        broker1.onSessionOpened = { mockSession in
            mockSession.onConnectOverride = { _, _ in
                throw ClassifiedNinebotError(bleLinkErrorKind: .peripheralNotFound)
            }
        }

        let session1 = NinebotTelemetrySession(config: nbConfig)
        session1.onConnectionStateChanged = { state, _ in
            if state == .scanning, scanOnce.tryFire() {
                scanFallbackExp.fulfill()
            }
        }
        session1.start(profile: profile, broker: broker1, secretStore: store, logger: logger)
        await fulfillment(of: [scanFallbackExp], timeout: 2.0)

        let firstOpened = try XCTUnwrap(broker1.openedSessions.first)
        XCTAssertEqual(firstOpened.lastConnectMode, .awaitPowerOn())
        XCTAssertEqual(broker1.scanCalls.last?.slot, .vehicleHead)
        XCTAssertEqual(broker1.scanCalls.last?.allowDuplicates, false)
        session1.stop()

        // 2. When autoConnect == false, start() stays idle and triggerManualConnect() initiates connect on demand
        nbConfig.autoConnect = false
        profile.pluginConfigs[NinebotTelemetrySession.pluginID] = nbConfig.encodedData()

        let broker2 = MockNinebotBroker()
        let manualOpenedExp = expectation(description: "Manual connect opens link session when autoConnect is off")
        let manualOnce = OnceBox()
        broker2.onSessionOpened = { _ in
            if manualOnce.tryFire() {
                manualOpenedExp.fulfill()
            }
        }

        let session2 = NinebotTelemetrySession(config: nbConfig)
        session2.start(profile: profile, broker: broker2, secretStore: store, logger: logger)
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertTrue(broker2.openedSessions.isEmpty, "autoConnect == false must not open BLE session on start()")
        XCTAssertTrue(broker2.scanCalls.isEmpty, "autoConnect == false must not scan on start()")

        session2.triggerManualConnect()
        await fulfillment(of: [manualOpenedExp], timeout: 2.0)
        session2.stop()
    }
}
