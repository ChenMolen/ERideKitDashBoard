import ERideDomain
import ERideRadio
import Foundation
import PluginBatteryANTBMS
import PluginBatteryDalyBMS
import PluginBatteryJKBMS
import PluginControllerFarDriver
import PluginVehicleM365
import PluginVehicleOpenCAN

// MARK: - Shared Chunk Delivery Helper

private func deliverBLEChunks(
    _ data: Data,
    characteristicUUID: String,
    on session: MockBLELinkSession,
    mtuChunkSize: Int?,
    attemptToken: UInt64
) {
    guard let mtuChunkSize, mtuChunkSize > 0, data.count > mtuChunkSize else {
        session.simulateIncomingValue(
            characteristicUUID: characteristicUUID,
            data: data,
            attemptToken: attemptToken
        )
        return
    }
    let bytes = [UInt8](data)
    var offset = 0
    while offset < bytes.count {
        let end = min(offset + mtuChunkSize, bytes.count)
        session.simulateIncomingValue(
            characteristicUUID: characteristicUUID,
            data: Data(bytes[offset..<end]),
            attemptToken: attemptToken
        )
        offset = end
    }
}

// MARK: - 1. Simulated M365 Responder

/// Simulates a Xiaomi M365 / legacy `55 AA` & `5A A5` read-only BLE peripheral over `MockBLERadioBroker` (`6E400002` -> `6E400003`).
public final class SimulatedM365Responder: @unchecked Sendable {
    private let lock = NSLock()
    private weak var broker: MockBLERadioBroker?
    private weak var explicitSession: MockBLELinkSession?
    private var pollTask: Task<Void, Never>?

    private var lastSessionID: UUID?
    private var lastConnectCount: Int = -1
    private var processedRequestCount: Int = 0
    private var processedReadCount: Int = 0

    private var _variant: M365FrameVariant
    private var _gattDeviceName: String
    private var _mtuChunkSize: Int?
    private var _respondToCommands: Bool = true
    private var _escMotorPayload: [UInt8]
    private var _bmsVoltageRaw: UInt16
    private var _bmsCurrentRaw: Int16
    private var _bmsPercent: UInt16
    private var _bmsRemainingMah: UInt16
    private var _bmsTemps: (UInt8, UInt8)
    private var _escRangeKm100: UInt16

    private var _recordedReads: [(dst: UInt8, arg: UInt8)] = []
    private var _unexpectedWrites: [Data] = []
    private var _sentReplyCount: Int = 0

    public init(
        broker: MockBLERadioBroker? = nil,
        session: MockBLELinkSession? = nil,
        variant: M365FrameVariant = .classic55AA,
        gattDeviceName: String = "MIScooter4200",
        speedKmh: Double = 24.5,
        batteryPercent: UInt16 = 82,
        batteryVoltageVolts: Double = 41.2,
        currentAmps: Double = 12.5,
        controllerTempC: Double = 36.0,
        estimatedRangeKm: Double = 28.4,
        mtuChunkSize: Int? = nil
    ) {
        self.broker = broker
        self.explicitSession = session
        self._variant = (variant == .auto) ? .classic55AA : variant
        self._gattDeviceName = gattDeviceName
        self._mtuChunkSize = mtuChunkSize
        self._bmsVoltageRaw = UInt16(max(0, min(65_000, Int((batteryVoltageVolts * 100.0).rounded()))))
        self._bmsCurrentRaw = Int16(max(-30_000, min(30_000, Int((currentAmps * 100.0).rounded()))))
        self._bmsPercent = min(100, batteryPercent)
        self._bmsRemainingMah = 9850
        self._bmsTemps = (52, 54) // raw - 20 => 32C, 34C
        self._escRangeKm100 = UInt16(max(0, min(30_000, Int((estimatedRangeKm * 100.0).rounded()))))
        self._escMotorPayload = Self.makeESCMotorInfoPayload(
            speedKmh: speedKmh,
            batteryPercent: UInt8(min(100, batteryPercent)),
            controllerTempC: controllerTempC,
            mode: 2,
            odometerMeters: 125_400
        )
    }

    deinit {
        pollTask?.cancel()
    }

    public var variant: M365FrameVariant {
        get { lock.withLock { _variant } }
        set { lock.withLock { _variant = (newValue == .auto) ? .classic55AA : newValue } }
    }

    public var mtuChunkSize: Int? {
        get { lock.withLock { _mtuChunkSize } }
        set { lock.withLock { _mtuChunkSize = newValue } }
    }

    public var respondToCommands: Bool {
        get { lock.withLock { _respondToCommands } }
        set { lock.withLock { _respondToCommands = newValue } }
    }

    public var recordedReads: [(dst: UInt8, arg: UInt8)] { lock.withLock { _recordedReads } }
    public var unexpectedWrites: [Data] { lock.withLock { _unexpectedWrites } }
    public var sentReplyCount: Int { lock.withLock { _sentReplyCount } }

    public func resetStats() {
        lock.withLock {
            _recordedReads.removeAll()
            _unexpectedWrites.removeAll()
            _sentReplyCount = 0
        }
    }

    public func start(pollInterval: TimeInterval = 0.01) {
        lock.withLock {
            pollTask?.cancel()
            let sleepNanos = UInt64(max(0.002, pollInterval) * 1_000_000_000)
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    self?.processPending()
                    try? await Task.sleep(nanoseconds: sleepNanos)
                }
            }
        }
    }

    public func stop() {
        lock.withLock {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    public func processPending() {
        guard let session = lock.withLock({ explicitSession }) ?? broker?.session(for: .vehicleHead),
              session.state.isConnected else {
            return
        }

        let sessionID = session.sessionID
        let connectCount = session.connectCount
        let requests = session.sentWriteRequests
        let readRequests = session.readRequests
        let attemptToken = session.activeAttemptToken

        var repliesToSend: [(uuid: String, data: Data)] = []
        var chunkSize: Int?

        lock.withLock {
            if lastSessionID != sessionID || lastConnectCount != connectCount {
                lastSessionID = sessionID
                lastConnectCount = connectCount
                processedRequestCount = 0
                processedReadCount = 0
            }
            chunkSize = _mtuChunkSize

            if processedReadCount < readRequests.count {
                let pendingReads = readRequests[processedReadCount...]
                processedReadCount = readRequests.count
                for charUUID in pendingReads where BLERadioUUID.matches(charUUID, M365VehicleHeadPlugin.deviceNameUUID) {
                    if !_gattDeviceName.isEmpty {
                        repliesToSend.append((M365VehicleHeadPlugin.deviceNameUUID, Data(_gattDeviceName.utf8)))
                    }
                }
            }

            if processedRequestCount < requests.count {
                let pending = requests[processedRequestCount...]
                processedRequestCount = requests.count
                for req in pending {
                    guard let decoded = try? M365Frame.decode(req.data), decoded.cmd == 0x01 else {
                        _unexpectedWrites.append(req.data)
                        continue
                    }
                    _recordedReads.append((dst: decoded.dst, arg: decoded.arg))
                    guard _respondToCommands else { continue }
                    if let reply = buildReply(for: decoded) {
                        repliesToSend.append((M365VehicleHeadPlugin.nordicNotifyUUID, reply.encode()))
                        _sentReplyCount += 1
                    }
                }
            }
        }

        for entry in repliesToSend {
            if BLERadioUUID.matches(entry.uuid, M365VehicleHeadPlugin.deviceNameUUID) {
                session.simulateIncomingValue(
                    characteristicUUID: entry.uuid,
                    data: entry.data,
                    attemptToken: attemptToken
                )
            } else {
                deliverBLEChunks(
                    entry.data,
                    characteristicUUID: entry.uuid,
                    on: session,
                    mtuChunkSize: chunkSize,
                    attemptToken: attemptToken
                )
            }
        }
    }

    private func buildReply(for req: M365Frame) -> M365Frame? {
        let replyVariant: M365FrameVariant = (_variant == .extended5AA5 || req.variant == .extended5AA5) ? .extended5AA5 : .classic55AA
        let isBMS = req.dst == M365Frame.bmsRequestAddress
        let srcAddr: UInt8 = isBMS ? M365Frame.bmsResponseAddress : M365Frame.escTelemetryAddress
        let classicDst: UInt8 = isBMS ? M365Frame.bmsResponseAddress : M365Frame.escTelemetryAddress
        let dstAddr: UInt8 = (replyVariant == .extended5AA5) ? M365Frame.appSourceAddress : classicDst

        let payload: [UInt8]
        switch (req.dst, req.arg) {
        case (M365Frame.escRequestAddress, 0xB0):
            payload = _escMotorPayload
        case (M365Frame.escRequestAddress, 0x26):
            payload = [_escMotorPayload[10], _escMotorPayload[11]]
        case (M365Frame.escRequestAddress, 0x25):
            payload = [UInt8(_escRangeKm100 & 0xFF), UInt8(_escRangeKm100 >> 8)]
        case (M365Frame.escRequestAddress, 0x3A):
            payload = [0x68, 0x01] // 360s
        case (M365Frame.escRequestAddress, 0x7B):
            payload = [0x00, 0x00] // unlocked
        case (M365Frame.bmsRequestAddress, 0x31):
            payload = [UInt8(_bmsRemainingMah & 0xFF), UInt8(_bmsRemainingMah >> 8)]
        case (M365Frame.bmsRequestAddress, 0x32):
            payload = [UInt8(_bmsPercent & 0xFF), UInt8(_bmsPercent >> 8)]
        case (M365Frame.bmsRequestAddress, 0x33):
            let raw = UInt16(bitPattern: _bmsCurrentRaw)
            payload = [UInt8(raw & 0xFF), UInt8(raw >> 8)]
        case (M365Frame.bmsRequestAddress, 0x34):
            payload = [UInt8(_bmsVoltageRaw & 0xFF), UInt8(_bmsVoltageRaw >> 8)]
        case (M365Frame.bmsRequestAddress, 0x35):
            payload = [_bmsTemps.0, _bmsTemps.1]
        default:
            return nil
        }

        return M365Frame(
            variant: replyVariant,
            src: srcAddr,
            dst: dstAddr,
            cmd: 0x01,
            arg: req.arg,
            payload: Data(payload)
        )
    }

    public static func makeESCMotorInfoPayload(
        speedKmh: Double,
        batteryPercent: UInt8,
        controllerTempC: Double,
        mode: UInt16 = 2,
        odometerMeters: UInt32 = 125_400,
        faultFlags: UInt16 = 0,
        warningCode: UInt16 = 0,
        statusRaw: UInt16 = 0x0001
    ) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: 32)
        bytes[0] = UInt8(faultFlags & 0xFF)
        bytes[1] = UInt8(faultFlags >> 8)
        bytes[2] = UInt8(warningCode & 0xFF)
        bytes[3] = UInt8(warningCode >> 8)
        bytes[4] = UInt8(statusRaw & 0xFF)
        bytes[5] = UInt8(statusRaw >> 8)
        bytes[6] = UInt8(mode & 0xFF)
        bytes[7] = UInt8(mode >> 8)
        bytes[8] = min(100, batteryPercent)
        let rawSpeed = Int16(clamping: Int((speedKmh * 1000.0).rounded()))
        let uSpeed = UInt16(bitPattern: rawSpeed)
        bytes[10] = UInt8(uSpeed & 0xFF)
        bytes[11] = UInt8(uSpeed >> 8)
        let rawTemp = Int16(clamping: Int((controllerTempC * 10.0).rounded()))
        let uTemp = UInt16(bitPattern: rawTemp)
        bytes[20] = UInt8(uTemp & 0xFF)
        bytes[21] = UInt8(uTemp >> 8)
        bytes[24] = UInt8(odometerMeters & 0xFF)
        bytes[25] = UInt8((odometerMeters >> 8) & 0xFF)
        bytes[26] = UInt8((odometerMeters >> 16) & 0xFF)
        bytes[27] = UInt8((odometerMeters >> 24) & 0xFF)
        return bytes
    }
}

// MARK: - 2. Simulated OpenCAN Responder

/// Simulates a read-only OpenCAN-over-BLE / ESP32 CAN bridge (SLCAN + GVRET) over custom 128-bit UUIDs.
/// Supports unsolicited frame pushes and verifies zero outbound writes occur (`DenyAllCommandGuardPolicy`).
public final class SimulatedOpenCANResponder: @unchecked Sendable {
    private let lock = NSLock()
    private weak var broker: MockBLERadioBroker?
    private weak var explicitSession: MockBLELinkSession?
    private var pollTask: Task<Void, Never>?

    private var lastSessionID: UUID?
    private var lastConnectCount: Int = -1
    private var processedWriteCount: Int = 0
    private var processedReadCount: Int = 0
    private var initialBurstDelivered: Bool = false

    private var _notifyCharacteristicUUID: String
    private var _gattDeviceName: String
    private var _mtuChunkSize: Int?
    private var _initialFrames: [Data]
    private var _queuedFrames: [Data] = []
    private var _unexpectedWrites: [(characteristicUUID: String?, data: Data)] = []
    private var _pushedFrameCount: Int = 0

    public init(
        broker: MockBLERadioBroker? = nil,
        session: MockBLELinkSession? = nil,
        notifyCharacteristicUUID: String = OpenCANVehicleHeadPlugin.defaultNotifyUUID,
        gattDeviceName: String = "ESP32-OpenCAN",
        initialFrames: [Data] = [],
        mtuChunkSize: Int? = nil
    ) {
        self.broker = broker
        self.explicitSession = session
        self._notifyCharacteristicUUID = notifyCharacteristicUUID
        self._gattDeviceName = gattDeviceName
        self._initialFrames = initialFrames
        self._mtuChunkSize = mtuChunkSize
    }

    deinit {
        pollTask?.cancel()
    }

    public var mtuChunkSize: Int? {
        get { lock.withLock { _mtuChunkSize } }
        set { lock.withLock { _mtuChunkSize = newValue } }
    }

    public var unexpectedWrites: [(characteristicUUID: String?, data: Data)] {
        lock.withLock { _unexpectedWrites }
    }

    public var pushedFrameCount: Int {
        lock.withLock { _pushedFrameCount }
    }

    public func enqueueRaw(_ data: Data) {
        lock.withLock { _queuedFrames.append(data) }
        processOnce()
    }

    public func enqueueSLCAN(_ frame: OpenCANFrame) {
        enqueueRaw(OpenCANSLCANCodec.encode(frame))
    }

    public func enqueueGVRETTimestamped(_ frame: OpenCANFrame, timestampUs: UInt32 = 1_000) {
        enqueueRaw(OpenCANGVRETCodec.encodeTimestamped(frame, timestampUs: timestampUs))
    }

    public func enqueueGVRETCompact(_ frame: OpenCANFrame) {
        enqueueRaw(OpenCANGVRETCodec.encodeCompact(frame))
    }

    public func resetStats() {
        lock.withLock {
            _unexpectedWrites.removeAll()
            _pushedFrameCount = 0
            _queuedFrames.removeAll()
            initialBurstDelivered = false
        }
    }

    public func start(pollInterval: TimeInterval = 0.01) {
        lock.withLock {
            pollTask?.cancel()
            let sleepNanos = UInt64(max(0.002, pollInterval) * 1_000_000_000)
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    self?.processOnce()
                    try? await Task.sleep(nanoseconds: sleepNanos)
                }
            }
        }
    }

    public func stop() {
        lock.withLock {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    public func processOnce() {
        guard let session = lock.withLock({ explicitSession }) ?? broker?.session(for: .vehicleHead),
              session.state.isConnected else {
            return
        }

        let sessionID = session.sessionID
        let connectCount = session.connectCount
        let writes = session.sentWriteRequests
        let reads = session.readRequests
        let notifyRequests = session.notifyRequests
        let attemptToken = session.activeAttemptToken

        var toDeliver: [(uuid: String, data: Data)] = []
        var chunkSize: Int?
        var notifyUUID: String = OpenCANVehicleHeadPlugin.defaultNotifyUUID

        lock.withLock {
            if lastSessionID != sessionID || lastConnectCount != connectCount {
                lastSessionID = sessionID
                lastConnectCount = connectCount
                processedWriteCount = 0
                processedReadCount = 0
                initialBurstDelivered = false
            }
            chunkSize = _mtuChunkSize
            notifyUUID = _notifyCharacteristicUUID

            if processedWriteCount < writes.count {
                let pendingWrites = writes[processedWriteCount...]
                processedWriteCount = writes.count
                _unexpectedWrites.append(contentsOf: pendingWrites.map { ($0.characteristicUUID, $0.data) })
            }

            if processedReadCount < reads.count {
                let pendingReads = reads[processedReadCount...]
                processedReadCount = reads.count
                for charUUID in pendingReads where BLERadioUUID.matches(charUUID, OpenCANVehicleHeadPlugin.deviceNameUUID) {
                    if !_gattDeviceName.isEmpty {
                        toDeliver.append((OpenCANVehicleHeadPlugin.deviceNameUUID, Data(_gattDeviceName.utf8)))
                    }
                }
            }

            let notifySubscribed = notifyRequests.contains {
                BLERadioUUID.matches($0.characteristicUUID, notifyUUID) && $0.enabled
            }
            if notifySubscribed {
                if !initialBurstDelivered && !_initialFrames.isEmpty {
                    initialBurstDelivered = true
                    for frame in _initialFrames {
                        toDeliver.append((notifyUUID, frame))
                        _pushedFrameCount += 1
                    }
                }
                if !_queuedFrames.isEmpty {
                    for frame in _queuedFrames {
                        toDeliver.append((notifyUUID, frame))
                        _pushedFrameCount += 1
                    }
                    _queuedFrames.removeAll()
                }
            }
        }

        for entry in toDeliver {
            if BLERadioUUID.matches(entry.uuid, OpenCANVehicleHeadPlugin.deviceNameUUID) {
                session.simulateIncomingValue(characteristicUUID: entry.uuid, data: entry.data, attemptToken: attemptToken)
            } else {
                deliverBLEChunks(
                    entry.data,
                    characteristicUUID: entry.uuid,
                    on: session,
                    mtuChunkSize: chunkSize,
                    attemptToken: attemptToken
                )
            }
        }
    }
}

// MARK: - 3. Simulated FarDriver Responder

/// Simulates a FarDriver `0xAA` + CRC16 controller over `MockBLERadioBroker` (`FFE0`/`FFE1` or `FFEC`).
/// Supports both unsolicited telemetry/config bursts and keepalive write recording.
public final class SimulatedFarDriverResponder: @unchecked Sendable {
    private let lock = NSLock()
    private weak var broker: MockBLERadioBroker?
    private weak var explicitSession: MockBLELinkSession?
    private var pollTask: Task<Void, Never>?

    private var lastSessionID: UUID?
    private var lastConnectCount: Int = -1
    private var processedWriteCount: Int = 0
    private var initialBurstDelivered: Bool = false

    private var _characteristicUUID: String
    private var _mtuChunkSize: Int?
    private var _initialFrames: [Data]
    private var _queuedFrames: [Data] = []
    private var _recordedKeepaliveWrites: [Data] = []
    private var _unexpectedWrites: [Data] = []
    private var _pushedFrameCount: Int = 0

    public init(
        broker: MockBLERadioBroker? = nil,
        session: MockBLELinkSession? = nil,
        characteristicUUID: String = FarDriverProtocol.notifyCharacteristicUUIDString,
        initialFrames: [Data] = [],
        mtuChunkSize: Int? = nil
    ) {
        self.broker = broker
        self.explicitSession = session
        self._characteristicUUID = characteristicUUID
        self._initialFrames = initialFrames
        self._mtuChunkSize = mtuChunkSize
    }

    deinit {
        pollTask?.cancel()
    }

    public var mtuChunkSize: Int? {
        get { lock.withLock { _mtuChunkSize } }
        set { lock.withLock { _mtuChunkSize = newValue } }
    }

    public var recordedKeepaliveWrites: [Data] { lock.withLock { _recordedKeepaliveWrites } }
    public var unexpectedWrites: [Data] { lock.withLock { _unexpectedWrites } }
    public var pushedFrameCount: Int { lock.withLock { _pushedFrameCount } }

    public func enqueueFrame(_ frame: Data, characteristicUUID: String? = nil) {
        lock.withLock {
            if let characteristicUUID {
                _characteristicUUID = characteristicUUID
            }
            _queuedFrames.append(frame)
        }
        processOnce()
    }

    public func resetStats() {
        lock.withLock {
            _recordedKeepaliveWrites.removeAll()
            _unexpectedWrites.removeAll()
            _pushedFrameCount = 0
            _queuedFrames.removeAll()
            initialBurstDelivered = false
        }
    }

    public func start(pollInterval: TimeInterval = 0.01) {
        lock.withLock {
            pollTask?.cancel()
            let sleepNanos = UInt64(max(0.002, pollInterval) * 1_000_000_000)
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    self?.processOnce()
                    try? await Task.sleep(nanoseconds: sleepNanos)
                }
            }
        }
    }

    public func stop() {
        lock.withLock {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    public func processOnce() {
        guard let session = lock.withLock({ explicitSession }) ?? broker?.session(for: .controller),
              session.state.isConnected else {
            return
        }

        let sessionID = session.sessionID
        let connectCount = session.connectCount
        let writes = session.sentWriteRequests
        let notifyRequests = session.notifyRequests
        let attemptToken = session.activeAttemptToken

        var toDeliver: [Data] = []
        var chunkSize: Int?
        var charUUID = FarDriverProtocol.notifyCharacteristicUUIDString

        lock.withLock {
            if lastSessionID != sessionID || lastConnectCount != connectCount {
                lastSessionID = sessionID
                lastConnectCount = connectCount
                processedWriteCount = 0
                initialBurstDelivered = false
            }
            chunkSize = _mtuChunkSize
            charUUID = _characteristicUUID

            if processedWriteCount < writes.count {
                let pending = writes[processedWriteCount...]
                processedWriteCount = writes.count
                let policy = FarDriverCommandGuardPolicy(allowKeepalive: true)
                for req in pending {
                    if case .allowed = policy.validateOutbound(req.data, permission: .readOnlyTelemetry) {
                        _recordedKeepaliveWrites.append(req.data)
                    } else {
                        _unexpectedWrites.append(req.data)
                    }
                }
            }

            let subscribed = notifyRequests.contains {
                BLERadioUUID.matches($0.characteristicUUID, charUUID) && $0.enabled
            }
            if subscribed {
                if !initialBurstDelivered && !_initialFrames.isEmpty {
                    initialBurstDelivered = true
                    toDeliver.append(contentsOf: _initialFrames)
                    _pushedFrameCount += _initialFrames.count
                }
                if !_queuedFrames.isEmpty {
                    toDeliver.append(contentsOf: _queuedFrames)
                    _pushedFrameCount += _queuedFrames.count
                    _queuedFrames.removeAll()
                }
            }
        }

        for frame in toDeliver {
            deliverBLEChunks(
                frame,
                characteristicUUID: charUUID,
                on: session,
                mtuChunkSize: chunkSize,
                attemptToken: attemptToken
            )
        }
    }

    /// Builds a valid 16-byte `0xAA` FarDriver frame with CRC16 for a bucket index (`id in 0..<0x37`) and 12-byte payload.
    public static func makeFrame(id: UInt8, flags: UInt8 = 0, payload: [UInt8]) -> Data {
        var bytes: [UInt8] = [FarDriverProtocol.frameMagic, ((flags & 0x03) << 6) | (id & 0x3F)]
        let padded = Array(payload.prefix(12)) + [UInt8](repeating: 0, count: max(0, 12 - payload.count))
        bytes.append(contentsOf: padded)
        let crc = FarDriverProtocol.computeCRC16(bytes)
        bytes.append(crc.a)
        bytes.append(crc.b)
        return Data(bytes)
    }
}

// MARK: - 4. Simulated JK BMS Responder

/// Simulates a JK / Jikong `55 AA EB 90` Smart BMS over `MockBLERadioBroker` (`FFE0`/`FFE1`, default 20B MTU chunks).
public final class SimulatedJKBMSResponder: @unchecked Sendable {
    private let lock = NSLock()
    private weak var broker: MockBLERadioBroker?
    private weak var explicitSession: MockBLELinkSession?
    private var pollTask: Task<Void, Never>?

    private var lastSessionID: UUID?
    private var lastConnectCount: Int = -1
    private var processedWriteCount: Int = 0

    private var _cellInfoFrame: Data
    private var _deviceInfoFrame: Data
    private var _mtuChunkSize: Int?
    private var _leadingGarbage: Data
    private var _respondToCommands: Bool = true
    private var _recordedCommands: [UInt8] = []
    private var _unexpectedWrites: [Data] = []
    private var _sentReplyCount: Int = 0

    public init(
        broker: MockBLERadioBroker? = nil,
        session: MockBLELinkSession? = nil,
        cellInfoFrame: Data? = nil,
        deviceInfoFrame: Data? = nil,
        mtuChunkSize: Int? = 20,
        leadingGarbage: Data = Data()
    ) {
        self.broker = broker
        self.explicitSession = session
        self._cellInfoFrame = cellInfoFrame ?? Self.makeCellInfo24SFrame()
        self._deviceInfoFrame = deviceInfoFrame ?? Self.makeDeviceInfoFrame()
        self._mtuChunkSize = mtuChunkSize
        self._leadingGarbage = leadingGarbage
    }

    deinit {
        pollTask?.cancel()
    }

    public var mtuChunkSize: Int? {
        get { lock.withLock { _mtuChunkSize } }
        set { lock.withLock { _mtuChunkSize = newValue } }
    }

    public var respondToCommands: Bool {
        get { lock.withLock { _respondToCommands } }
        set { lock.withLock { _respondToCommands = newValue } }
    }

    public var recordedCommands: [UInt8] { lock.withLock { _recordedCommands } }
    public var unexpectedWrites: [Data] { lock.withLock { _unexpectedWrites } }
    public var sentReplyCount: Int { lock.withLock { _sentReplyCount } }

    public func setCellInfoFrame(_ data: Data) {
        lock.withLock { _cellInfoFrame = data }
    }

    public func resetStats() {
        lock.withLock {
            _recordedCommands.removeAll()
            _unexpectedWrites.removeAll()
            _sentReplyCount = 0
        }
    }

    public func start(pollInterval: TimeInterval = 0.01) {
        lock.withLock {
            pollTask?.cancel()
            let sleepNanos = UInt64(max(0.002, pollInterval) * 1_000_000_000)
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    self?.processPendingWrites()
                    try? await Task.sleep(nanoseconds: sleepNanos)
                }
            }
        }
    }

    public func stop() {
        lock.withLock {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    public func processPendingWrites() {
        guard let session = lock.withLock({ explicitSession }) ?? broker?.session(for: .batteryBMS),
              session.state.isConnected else {
            return
        }

        let sessionID = session.sessionID
        let connectCount = session.connectCount
        let writes = session.sentWriteRequests
        let attemptToken = session.activeAttemptToken

        var replies: [Data] = []
        var chunkSize: Int?

        lock.withLock {
            if lastSessionID != sessionID || lastConnectCount != connectCount {
                lastSessionID = sessionID
                lastConnectCount = connectCount
                processedWriteCount = 0
            }
            chunkSize = _mtuChunkSize

            guard processedWriteCount < writes.count else { return }
            let pending = writes[processedWriteCount...]
            processedWriteCount = writes.count

            let policy = JKBMSCommandGuardPolicy()
            for req in pending {
                guard case .allowed = policy.validateOutbound(req.data, permission: .readOnlyTelemetry) else {
                    _unexpectedWrites.append(req.data)
                    continue
                }
                let bytes = [UInt8](req.data)
                let cmd = bytes[4]
                _recordedCommands.append(cmd)
                guard _respondToCommands else { continue }

                let frame: Data
                if cmd == JKBMSReadOnlyCommand.deviceInfo.rawValue {
                    frame = _deviceInfoFrame
                } else {
                    frame = _cellInfoFrame
                }
                if !_leadingGarbage.isEmpty {
                    replies.append(_leadingGarbage + frame)
                } else {
                    replies.append(frame)
                }
                _sentReplyCount += 1
            }
        }

        for reply in replies {
            deliverBLEChunks(
                reply,
                characteristicUUID: JKBMSProtocol.notifyCharacteristicUUIDString,
                on: session,
                mtuChunkSize: chunkSize,
                attemptToken: attemptToken
            )
        }
    }

    public static func makeCellInfo24SFrame(
        cellCount: Int = 20,
        cellMv: UInt16 = 3600,
        packVoltageMv: UInt32 = 72_000,
        chargeCurrentMa: Int32 = -15_000, // negative = discharging on wire => +15 A discharge
        socPercent: UInt8 = 84,
        temp1DeciC: Int16 = 285,
        temp2DeciC: Int16 = 290,
        mosTempDeciC: Int16 = 330
    ) -> Data {
        var b = [UInt8](repeating: 0, count: JKBMSProtocol.responseFrameLength)
        b[0] = 0x55; b[1] = 0xAA; b[2] = 0xEB; b[3] = 0x90
        b[4] = JKBMSFrameType.cellInfo.rawValue
        b[5] = 0x01
        let clampedCells = max(1, min(24, cellCount))
        for i in 0..<clampedCells {
            let mv = cellMv &+ UInt16(i == 0 ? 0 : (i == 1 ? 15 : 5))
            b[6 + i * 2] = UInt8(mv & 0xFF)
            b[7 + i * 2] = UInt8(mv >> 8)
        }
        let mask: UInt32 = clampedCells == 32 ? UInt32.max : ((UInt32(1) << clampedCells) - 1)
        writeU32LE(&b, offset: 54, value: mask)
        writeU16LE(&b, offset: 58, value: cellMv)
        writeU16LE(&b, offset: 60, value: 15)
        b[62] = 1
        b[63] = 0
        writeU32LE(&b, offset: 118, value: packVoltageMv)
        writeU32LE(&b, offset: 126, value: UInt32(bitPattern: chargeCurrentMa))
        writeU16LE(&b, offset: 130, value: UInt16(bitPattern: temp1DeciC))
        writeU16LE(&b, offset: 132, value: UInt16(bitPattern: temp2DeciC))
        writeU16LE(&b, offset: 134, value: UInt16(bitPattern: mosTempDeciC))
        b[141] = socPercent
        writeU32LE(&b, offset: 142, value: 25_200)
        writeU32LE(&b, offset: 146, value: 30_000)
        writeU32LE(&b, offset: 150, value: 42)
        b[158] = 98
        b[166] = 1
        b[167] = 1
        b[299] = JKBMSProtocol.computeSum8(Array(b[0..<299]))
        return Data(b)
    }

    public static func makeDeviceInfoFrame(
        vendorID: String = "JK_B2A24S20P",
        hardwareVersion: String = "10.0",
        softwareVersion: String = "10.12",
        deviceName: String = "JK-B2A24S"
    ) -> Data {
        var b = [UInt8](repeating: 0, count: JKBMSProtocol.responseFrameLength)
        b[0] = 0x55; b[1] = 0xAA; b[2] = 0xEB; b[3] = 0x90
        b[4] = JKBMSFrameType.deviceInfo.rawValue
        b[5] = 0x01
        writeASCII(vendorID, into: &b, offset: 6, maxLen: 16)
        writeASCII(hardwareVersion, into: &b, offset: 22, maxLen: 8)
        writeASCII(softwareVersion, into: &b, offset: 30, maxLen: 8)
        writeASCII(deviceName, into: &b, offset: 46, maxLen: 16)
        b[299] = JKBMSProtocol.computeSum8(Array(b[0..<299]))
        return Data(b)
    }

    private static func writeU16LE(_ b: inout [UInt8], offset: Int, value: UInt16) {
        b[offset] = UInt8(value & 0xFF)
        b[offset + 1] = UInt8(value >> 8)
    }

    private static func writeU32LE(_ b: inout [UInt8], offset: Int, value: UInt32) {
        b[offset] = UInt8(value & 0xFF)
        b[offset + 1] = UInt8((value >> 8) & 0xFF)
        b[offset + 2] = UInt8((value >> 16) & 0xFF)
        b[offset + 3] = UInt8((value >> 24) & 0xFF)
    }

    private static func writeASCII(_ text: String, into b: inout [UInt8], offset: Int, maxLen: Int) {
        let bytes = Array(text.utf8.prefix(maxLen))
        for (i, byte) in bytes.enumerated() {
            b[offset + i] = byte
        }
    }
}

// MARK: - 5. Simulated ANT BMS Responder

/// Simulates an ANT Smart BMS (`7E A1` & legacy `AA 55 AA FF`) over `MockBLERadioBroker`,
/// auditing that outbound writes hit `preset.writeCharacteristicUUID` (`writeCharacteristicUUIDs.first`).
public final class SimulatedANTBMSResponder: @unchecked Sendable {
    private let lock = NSLock()
    private weak var broker: MockBLERadioBroker?
    private weak var explicitSession: MockBLELinkSession?
    private var pollTask: Task<Void, Never>?

    private var lastSessionID: UUID?
    private var lastConnectCount: Int = -1
    private var processedWriteCount: Int = 0

    private var _preset: ANTBMSCharacteristicPreset
    private var _status7EA1Frame: Data
    private var _deviceInfo7EA1Frame: Data
    private var _legacyStatusFrame: Data
    private var _mtuChunkSize: Int?
    private var _respondToCommands: Bool = true
    private var _recordedRequests: [Data] = []
    private var _unexpectedWrites: [Data] = []
    private var _writeCharacteristicMismatches: [String] = []
    private var _sentReplyCount: Int = 0

    public init(
        broker: MockBLERadioBroker? = nil,
        session: MockBLELinkSession? = nil,
        preset: ANTBMSCharacteristicPreset = .ffe1Shared,
        status7EA1Frame: Data? = nil,
        deviceInfo7EA1Frame: Data? = nil,
        legacyStatusFrame: Data? = nil,
        mtuChunkSize: Int? = nil
    ) {
        self.broker = broker
        self.explicitSession = session
        self._preset = preset
        self._status7EA1Frame = status7EA1Frame ?? Self.make7EA1StatusFrame()
        self._deviceInfo7EA1Frame = deviceInfo7EA1Frame ?? Self.make7EA1DeviceInfoFrame()
        self._legacyStatusFrame = legacyStatusFrame ?? Self.makeLegacyAA55Frame()
        self._mtuChunkSize = mtuChunkSize
    }

    deinit {
        pollTask?.cancel()
    }

    public var preset: ANTBMSCharacteristicPreset {
        get { lock.withLock { _preset } }
        set { lock.withLock { _preset = newValue } }
    }

    public var mtuChunkSize: Int? {
        get { lock.withLock { _mtuChunkSize } }
        set { lock.withLock { _mtuChunkSize = newValue } }
    }

    public var respondToCommands: Bool {
        get { lock.withLock { _respondToCommands } }
        set { lock.withLock { _respondToCommands = newValue } }
    }

    public var recordedRequests: [Data] { lock.withLock { _recordedRequests } }
    public var unexpectedWrites: [Data] { lock.withLock { _unexpectedWrites } }
    public var writeCharacteristicMismatches: [String] { lock.withLock { _writeCharacteristicMismatches } }
    public var sentReplyCount: Int { lock.withLock { _sentReplyCount } }

    public func resetStats() {
        lock.withLock {
            _recordedRequests.removeAll()
            _unexpectedWrites.removeAll()
            _writeCharacteristicMismatches.removeAll()
            _sentReplyCount = 0
        }
    }

    public func start(pollInterval: TimeInterval = 0.01) {
        lock.withLock {
            pollTask?.cancel()
            let sleepNanos = UInt64(max(0.002, pollInterval) * 1_000_000_000)
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    self?.processPendingWrites()
                    try? await Task.sleep(nanoseconds: sleepNanos)
                }
            }
        }
    }

    public func stop() {
        lock.withLock {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    public func processPendingWrites() {
        guard let session = lock.withLock({ explicitSession }) ?? broker?.session(for: .batteryBMS),
              session.state.isConnected else {
            return
        }

        let sessionID = session.sessionID
        let connectCount = session.connectCount
        let writes = session.sentWriteRequests
        let attemptToken = session.activeAttemptToken

        var replies: [Data] = []
        var notifyUUID = ANTBMSProtocol.ffe1UUIDString
        var chunkSize: Int?

        lock.withLock {
            if lastSessionID != sessionID || lastConnectCount != connectCount {
                lastSessionID = sessionID
                lastConnectCount = connectCount
                processedWriteCount = 0
            }
            notifyUUID = _preset.notifyCharacteristicUUID
            chunkSize = _mtuChunkSize

            guard processedWriteCount < writes.count else { return }
            let pending = writes[processedWriteCount...]
            processedWriteCount = writes.count

            let policy = ANTBMSCommandGuardPolicy()
            for req in pending {
                if let charUUID = req.characteristicUUID {
                    if !BLERadioUUID.matches(charUUID, _preset.writeCharacteristicUUID) {
                        _writeCharacteristicMismatches.append(charUUID)
                    }
                } else {
                    _writeCharacteristicMismatches.append("nil")
                }

                guard case .allowed = policy.validateOutbound(req.data, permission: .readOnlyTelemetry) else {
                    _unexpectedWrites.append(req.data)
                    continue
                }

                _recordedRequests.append(req.data)
                guard _respondToCommands else { continue }

                let bytes = [UInt8](req.data)
                if bytes == [0xDB, 0xDB, 0x00, 0x00, 0x00, 0x00] {
                    replies.append(_legacyStatusFrame)
                    _sentReplyCount += 1
                } else if bytes.count == 10 && bytes[2] == 0x01 {
                    replies.append(_status7EA1Frame)
                    _sentReplyCount += 1
                } else if bytes.count == 10 && bytes[2] == 0x02 {
                    replies.append(_deviceInfo7EA1Frame)
                    _sentReplyCount += 1
                }
            }
        }

        for reply in replies {
            deliverBLEChunks(
                reply,
                characteristicUUID: notifyUUID,
                on: session,
                mtuChunkSize: chunkSize,
                attemptToken: attemptToken
            )
        }
    }

    public static func make7EA1StatusFrame(
        cellCount: Int = 20,
        cellMv: UInt16 = 3650,
        packVoltageVolts: Double = 73.0,
        wireCurrentAmps: Double = -12.0, // wire: -12A = discharging => +12A discharge
        socPercent: UInt16 = 78,
        mosTempC: Int16 = 34
    ) -> Data {
        let clampedCells = max(1, min(32, cellCount))
        let tempCount = 2
        let cellOffset = 34
        let tempOffset = cellOffset + clampedCells * 2
        let tailOffset = tempOffset + tempCount * 2
        let totalPayloadBytes = (tailOffset - 6) + 52
        let totalLen = 6 + totalPayloadBytes + 4

        var b = [UInt8](repeating: 0, count: totalLen)
        b[0] = 0x7E; b[1] = 0xA1; b[2] = 0x11
        b[3] = 0x00; b[4] = 0x00
        b[5] = UInt8(totalPayloadBytes)
        b[8] = UInt8(tempCount)
        b[9] = UInt8(clampedCells)

        for i in 0..<clampedCells {
            let mv = cellMv &+ UInt16(i == 0 ? 0 : 8)
            b[cellOffset + i * 2] = UInt8(mv & 0xFF)
            b[cellOffset + i * 2 + 1] = UInt8(mv >> 8)
        }
        writeU16LE(&b, offset: tempOffset, value: UInt16(bitPattern: 26))
        writeU16LE(&b, offset: tempOffset + 2, value: UInt16(bitPattern: 27))
        writeU16LE(&b, offset: tailOffset, value: UInt16(bitPattern: mosTempC))
        writeU16LE(&b, offset: tailOffset + 2, value: UInt16(bitPattern: 29))
        let packRaw = UInt16(max(0, min(65_000, Int((packVoltageVolts * 100.0).rounded()))))
        writeU16LE(&b, offset: tailOffset + 4, value: packRaw)
        let curRaw = Int16(clamping: Int((wireCurrentAmps * 10.0).rounded()))
        writeU16LE(&b, offset: tailOffset + 6, value: UInt16(bitPattern: curRaw))
        writeU16LE(&b, offset: tailOffset + 8, value: min(100, socPercent))
        writeU16LE(&b, offset: tailOffset + 10, value: 99)
        b[tailOffset + 12] = 1
        b[tailOffset + 13] = 1
        b[tailOffset + 14] = 0
        writeU16LE(&b, offset: tailOffset + 40, value: cellMv &+ 8)
        writeU16LE(&b, offset: tailOffset + 42, value: 2)
        writeU16LE(&b, offset: tailOffset + 44, value: cellMv)
        writeU16LE(&b, offset: tailOffset + 46, value: 1)
        writeU16LE(&b, offset: tailOffset + 48, value: 8)
        writeU16LE(&b, offset: tailOffset + 50, value: cellMv &+ 4)

        let crc = ANTBMSProtocol.crc16Modbus(Array(b[1..<(totalLen - 4)]))
        writeU16LE(&b, offset: totalLen - 4, value: crc)
        b[totalLen - 2] = 0xAA
        b[totalLen - 1] = 0x55
        return Data(b)
    }

    public static func make7EA1DeviceInfoFrame(
        model: String = "ANT-24S-200A",
        softwareVersion: String = "V2.1.4"
    ) -> Data {
        let dataLen = 32
        let totalLen = 6 + dataLen + 4
        var b = [UInt8](repeating: 0, count: totalLen)
        b[0] = 0x7E; b[1] = 0xA1; b[2] = 0x12
        b[3] = 0x6C; b[4] = 0x02
        b[5] = UInt8(dataLen)
        for (i, byte) in model.utf8.prefix(16).enumerated() { b[6 + i] = byte }
        for (i, byte) in softwareVersion.utf8.prefix(16).enumerated() { b[22 + i] = byte }
        let crc = ANTBMSProtocol.crc16Modbus(Array(b[1..<(totalLen - 4)]))
        writeU16LE(&b, offset: totalLen - 4, value: crc)
        b[totalLen - 2] = 0xAA
        b[totalLen - 1] = 0x55
        return Data(b)
    }

    public static func makeLegacyAA55Frame(
        cellCount: Int = 20,
        cellMv: UInt16 = 3620,
        packVoltageVolts: Double = 72.4,
        wireCurrentAmps: Double = -10.5,
        socPercent: UInt8 = 76
    ) -> Data {
        var b = [UInt8](repeating: 0, count: ANTBMSProtocol.legacyFrameLength)
        b[0] = 0xAA; b[1] = 0x55; b[2] = 0xAA; b[3] = 0xFF
        let packRaw = UInt16(max(0, min(65_000, Int((packVoltageVolts * 10.0).rounded()))))
        writeU16BE(&b, offset: 4, value: packRaw)
        let clampedCells = max(1, min(32, cellCount))
        for i in 0..<clampedCells {
            writeU16BE(&b, offset: 6 + i * 2, value: cellMv &+ UInt16(i == 0 ? 0 : 10))
        }
        let curRaw = Int32(clamping: Int((wireCurrentAmps * 10.0).rounded()))
        writeU32BE(&b, offset: 70, value: UInt32(bitPattern: curRaw))
        b[74] = min(100, socPercent)
        writeU16BE(&b, offset: 91, value: UInt16(bitPattern: 32))
        writeU16BE(&b, offset: 93, value: UInt16(bitPattern: 28))
        writeU16BE(&b, offset: 95, value: UInt16(bitPattern: 25))
        b[103] = 1
        b[104] = 1
        b[115] = 2
        writeU16BE(&b, offset: 116, value: cellMv &+ 10)
        b[118] = 1
        writeU16BE(&b, offset: 119, value: cellMv)
        writeU16BE(&b, offset: 121, value: cellMv &+ 5)
        b[123] = UInt8(clampedCells)
        let sum = ANTBMSProtocol.computeSum16(Array(b[4..<138]))
        writeU16BE(&b, offset: 138, value: sum)
        return Data(b)
    }

    private static func writeU16LE(_ b: inout [UInt8], offset: Int, value: UInt16) {
        b[offset] = UInt8(value & 0xFF)
        b[offset + 1] = UInt8(value >> 8)
    }

    private static func writeU16BE(_ b: inout [UInt8], offset: Int, value: UInt16) {
        b[offset] = UInt8(value >> 8)
        b[offset + 1] = UInt8(value & 0xFF)
    }

    private static func writeU32BE(_ b: inout [UInt8], offset: Int, value: UInt32) {
        b[offset] = UInt8((value >> 24) & 0xFF)
        b[offset + 1] = UInt8((value >> 16) & 0xFF)
        b[offset + 2] = UInt8((value >> 8) & 0xFF)
        b[offset + 3] = UInt8(value & 0xFF)
    }
}

// MARK: - 6. Simulated Daly BMS Responder

/// Simulates a Daly Smart BMS (`0xA5` 13B + `0xD2 0x03` Modbus-RTU) over `MockBLERadioBroker` (`FFF0`/`FFF1`/`FFF2`).
public final class SimulatedDalyBMSResponder: @unchecked Sendable {
    private let lock = NSLock()
    private weak var broker: MockBLERadioBroker?
    private weak var explicitSession: MockBLELinkSession?
    private var pollTask: Task<Void, Never>?

    private var lastSessionID: UUID?
    private var lastConnectCount: Int = -1
    private var processedWriteCount: Int = 0

    private var _a5Replies: [UInt8: Data]
    private var _modbusReply: Data
    private var _mtuChunkSize: Int?
    private var _respondToCommands: Bool = true
    private var _recordedA5Commands: [UInt8] = []
    private var _recordedModbusRequests: [Data] = []
    private var _unexpectedWrites: [Data] = []
    private var _writeCharacteristicMismatches: [String] = []
    private var _sentReplyCount: Int = 0

    public init(
        broker: MockBLERadioBroker? = nil,
        session: MockBLELinkSession? = nil,
        a5Replies: [UInt8: Data]? = nil,
        modbusReply: Data? = nil,
        mtuChunkSize: Int? = nil
    ) {
        self.broker = broker
        self.explicitSession = session
        self._a5Replies = a5Replies ?? Self.defaultA5Replies()
        self._modbusReply = modbusReply ?? Self.makeModbusResponse()
        self._mtuChunkSize = mtuChunkSize
    }

    deinit {
        pollTask?.cancel()
    }

    public var mtuChunkSize: Int? {
        get { lock.withLock { _mtuChunkSize } }
        set { lock.withLock { _mtuChunkSize = newValue } }
    }

    public var respondToCommands: Bool {
        get { lock.withLock { _respondToCommands } }
        set { lock.withLock { _respondToCommands = newValue } }
    }

    public var recordedA5Commands: [UInt8] { lock.withLock { _recordedA5Commands } }
    public var recordedModbusRequests: [Data] { lock.withLock { _recordedModbusRequests } }
    public var unexpectedWrites: [Data] { lock.withLock { _unexpectedWrites } }
    public var writeCharacteristicMismatches: [String] { lock.withLock { _writeCharacteristicMismatches } }
    public var sentReplyCount: Int { lock.withLock { _sentReplyCount } }

    public func setA5Reply(_ frame: Data, for command: DalyReadOnlyCommand) {
        lock.withLock { _a5Replies[command.rawValue] = frame }
    }

    public func setModbusReply(_ frame: Data) {
        lock.withLock { _modbusReply = frame }
    }

    public func resetStats() {
        lock.withLock {
            _recordedA5Commands.removeAll()
            _recordedModbusRequests.removeAll()
            _unexpectedWrites.removeAll()
            _writeCharacteristicMismatches.removeAll()
            _sentReplyCount = 0
        }
    }

    public func start(pollInterval: TimeInterval = 0.01) {
        lock.withLock {
            pollTask?.cancel()
            let sleepNanos = UInt64(max(0.002, pollInterval) * 1_000_000_000)
            pollTask = Task { [weak self] in
                while !Task.isCancelled {
                    self?.processPendingWrites()
                    try? await Task.sleep(nanoseconds: sleepNanos)
                }
            }
        }
    }

    public func stop() {
        lock.withLock {
            pollTask?.cancel()
            pollTask = nil
        }
    }

    public func processPendingWrites() {
        guard let session = lock.withLock({ explicitSession }) ?? broker?.session(for: .batteryBMS),
              session.state.isConnected else {
            return
        }

        let sessionID = session.sessionID
        let connectCount = session.connectCount
        let writes = session.sentWriteRequests
        let attemptToken = session.activeAttemptToken

        var replies: [Data] = []
        var chunkSize: Int?

        lock.withLock {
            if lastSessionID != sessionID || lastConnectCount != connectCount {
                lastSessionID = sessionID
                lastConnectCount = connectCount
                processedWriteCount = 0
            }
            chunkSize = _mtuChunkSize

            guard processedWriteCount < writes.count else { return }
            let pending = writes[processedWriteCount...]
            processedWriteCount = writes.count

            let policy = DalyBMSCommandGuardPolicy()
            for req in pending {
                if let charUUID = req.characteristicUUID {
                    if !BLERadioUUID.matches(charUUID, DalyBMSProtocol.writeUUIDString) {
                        _writeCharacteristicMismatches.append(charUUID)
                    }
                } else {
                    _writeCharacteristicMismatches.append("nil")
                }

                guard case .allowed = policy.validateOutbound(req.data, permission: .readOnlyTelemetry) else {
                    _unexpectedWrites.append(req.data)
                    continue
                }

                let bytes = [UInt8](req.data)
                if bytes[0] == DalyBMSProtocol.a5StartByte {
                    let cmd = bytes[2]
                    _recordedA5Commands.append(cmd)
                    if _respondToCommands, let reply = _a5Replies[cmd] {
                        replies.append(reply)
                        _sentReplyCount += 1
                    }
                } else if bytes[0] == DalyBMSProtocol.modbusDeviceAddress {
                    _recordedModbusRequests.append(req.data)
                    if _respondToCommands {
                        replies.append(_modbusReply)
                        _sentReplyCount += 1
                    }
                }
            }
        }

        for reply in replies {
            deliverBLEChunks(
                reply,
                characteristicUUID: DalyBMSProtocol.notifyUUIDString,
                on: session,
                mtuChunkSize: chunkSize,
                attemptToken: attemptToken
            )
        }
    }

    public static func makeA5Response(command: DalyReadOnlyCommand, dataBytes: [UInt8]) -> Data {
        var b: [UInt8] = [
            DalyBMSProtocol.a5StartByte,
            DalyBMSProtocol.a5SlaveAddress,
            command.rawValue,
            DalyBMSProtocol.a5DataLength
        ]
        let padded = Array(dataBytes.prefix(8)) + [UInt8](repeating: 0, count: max(0, 8 - dataBytes.count))
        b.append(contentsOf: padded)
        b.append(DalyBMSProtocol.computeSum8(b))
        return Data(b)
    }

    public static func defaultA5Replies(
        packVoltageVolts: Double = 72.0,
        wireCurrentAmps: Double = -14.0, // -14A wire => +14A discharge
        socPercent: Double = 79.5
    ) -> [UInt8: Data] {
        let packRaw = UInt16(max(0, min(65_000, Int((packVoltageVolts * 10.0).rounded()))))
        let curRaw = UInt16(max(0, min(65_000, Int((wireCurrentAmps * 10.0 + 30_000.0).rounded()))))
        let socRaw = UInt16(max(0, min(1000, Int((socPercent * 10.0).rounded()))))

        return [
            DalyReadOnlyCommand.packStatus.rawValue: makeA5Response(
                command: .packStatus,
                dataBytes: [
                    UInt8(packRaw >> 8), UInt8(packRaw & 0xFF),
                    UInt8(packRaw >> 8), UInt8(packRaw & 0xFF),
                    UInt8(curRaw >> 8), UInt8(curRaw & 0xFF),
                    UInt8(socRaw >> 8), UInt8(socRaw & 0xFF)
                ]
            ),
            DalyReadOnlyCommand.cellExtreme.rawValue: makeA5Response(
                command: .cellExtreme,
                dataBytes: [0x0E, 0x38, 2, 0x0E, 0x10, 1, 0x00, 0x00] // 3.640V max #2, 3.600V min #1
            ),
            DalyReadOnlyCommand.tempExtreme.rawValue: makeA5Response(
                command: .tempExtreme,
                dataBytes: [70, 1, 66, 2, 0, 0, 0, 0] // 30C #1, 26C #2
            ),
            DalyReadOnlyCommand.mosAndCapacity.rawValue: makeA5Response(
                command: .mosAndCapacity,
                dataBytes: [0x02, 0x01, 0x01, 0x2A, 0x00, 0x00, 0x5D, 0xC0] // discharging, chg+dsg ON, 24.000Ah
            ),
            DalyReadOnlyCommand.systemCounts.rawValue: makeA5Response(
                command: .systemCounts,
                dataBytes: [20, 2, 0x00, 0x01, 0x03, 0x00, 0x20, 0x00] // 20S, 2 temps, 32 cycles
            ),
            DalyReadOnlyCommand.cellVoltages.rawValue: makeA5Response(
                command: .cellVoltages,
                dataBytes: [1, 0x0E, 0x10, 0x0E, 0x38, 0x0E, 0x1A, 0x00]
            ),
            DalyReadOnlyCommand.temperatures.rawValue: makeA5Response(
                command: .temperatures,
                dataBytes: [1, 70, 66, 0, 0, 0, 0, 0]
            ),
            DalyReadOnlyCommand.cellBalancing.rawValue: makeA5Response(
                command: .cellBalancing,
                dataBytes: [0x02, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
            ),
            DalyReadOnlyCommand.faultFlags.rawValue: makeA5Response(
                command: .faultFlags,
                dataBytes: [0, 0, 0, 0, 0, 0, 0, 0]
            )
        ]
    }

    public static func makeModbusResponse(
        cellCount: Int = 20,
        cellMv: UInt16 = 3610,
        packVoltageVolts: Double = 72.2,
        wireCurrentAmps: Double = -11.5,
        socPercent: Double = 80.5
    ) -> Data {
        let regCount = 62 // 0x0000..0x003D
        var regs = [UInt16](repeating: 0, count: regCount)
        let clampedCells = max(1, min(32, cellCount))
        for i in 0..<clampedCells {
            regs[i] = cellMv &+ UInt16(i == 1 ? 15 : 0)
        }
        regs[0x20] = 68 // 28C
        regs[0x21] = 66 // 26C
        regs[0x28] = UInt16(max(0, min(65_000, Int((packVoltageVolts * 10.0).rounded()))))
        regs[0x29] = UInt16(max(0, min(65_000, Int((wireCurrentAmps * 10.0 + 30_000.0).rounded()))))
        regs[0x2A] = UInt16(max(0, min(1000, Int((socPercent * 10.0).rounded()))))
        regs[0x2B] = cellMv &+ 15
        regs[0x2C] = cellMv

        var bytes: [UInt8] = [
            DalyBMSProtocol.modbusDeviceAddress,
            DalyBMSProtocol.modbusReadHoldingFunction,
            UInt8(regCount * 2)
        ]
        for reg in regs {
            bytes.append(UInt8(reg >> 8))
            bytes.append(UInt8(reg & 0xFF))
        }
        let crc = DalyBMSProtocol.crc16Modbus(bytes)
        bytes.append(UInt8(crc & 0xFF))
        bytes.append(UInt8(crc >> 8))
        return Data(bytes)
    }
}
