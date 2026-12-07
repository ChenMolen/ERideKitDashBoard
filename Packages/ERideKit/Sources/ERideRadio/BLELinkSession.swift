import Combine
import CoreBluetooth
import ERideDomain
import Foundation

/// Managed per-slot GATT link session backed by `CBPeripheral`.
public final class BLELinkSession: NSObject, BLELinkSessionProtocol, CBPeripheralDelegate, @unchecked Sendable {
    public let slotID: BLESlotID
    public let permission: BLELinkPermission
    public let profile: BLELinkProfile
    public let guardPolicy: any CommandGuardPolicy
    internal let sessionID = UUID()

    private weak var broker: BLERadioBroker?
    private let bleQueue: DispatchQueue
    private let logger: (any RideLoggerProtocol)?
    private let lock = NSLock()

    // MARK: - Lock-Protected State
    private var _state: BLELinkSessionState = .idle
    private var _invalidated: Bool = false
    private var _connectedPeripheralID: UUID?
    private var _connectedPeripheralName: String?
    private var _discoveredCharacteristics: [String: [String]] = [:]

    private var attemptToken: UInt64 = 0
    private var targetPeripheralID: UUID?
    private var connectContinuation: CheckedContinuation<Void, Error>?

    private var _onStateChanged: (@Sendable (BLELinkSessionState) -> Void)?
    private var _onCharacteristicsDiscovered: (@Sendable ([String: [String]]) -> Void)?
    private var _onValueReceived: (@Sendable (_ characteristicUUID: String, _ data: Data) -> Void)?
    private var _onWriteFailure: (@Sendable (_ characteristicUUID: String, _ errorMessage: String) -> Void)?
    private var _onLog: (@Sendable (String) -> Void)?

    private let stateSubject = CurrentValueSubject<BLELinkSessionState, Never>(.idle)
    private var stateContinuations: [UUID: AsyncStream<BLELinkSessionState>.Continuation] = [:]

    // MARK: - bleQueue-Serialized GATT State
    private var queueToken: UInt64 = 0
    private var activeConnectMode: BLELinkConnectMode = .interactive()
    private var activePeripheral: CBPeripheral?
    private var characteristicsByUUID: [String: CBCharacteristic] = [:]
    private var characteristicKeysByService: [String: [String]] = [:]
    private var pendingServiceUUIDs: Set<String> = []
    private var awaitingPreSubscribeAuthUUID: String?
    private var pendingNotifyUUIDs: Set<String> = []
    private var didFinishGATTSetup: Bool = false

    private var writeQueue = BLEWriteQueue(maxDepth: 24)
    internal var writeMonitorsByChar: [String: SilentWriteModeMonitor] = [:]
    private var connectTimeoutWorkItem: DispatchWorkItem?
    private var authTimeoutWorkItem: DispatchWorkItem?
    private var notifyTimeoutWorkItem: DispatchWorkItem?
    private var settleWorkItem: DispatchWorkItem?
    internal var silentFlipWorkItemsByChar: [String: DispatchWorkItem] = [:]

    public init(
        slotID: BLESlotID,
        profile: BLELinkProfile,
        permission: BLELinkPermission,
        guardPolicy: any CommandGuardPolicy,
        broker: BLERadioBroker,
        bleQueue: DispatchQueue,
        logger: (any RideLoggerProtocol)? = nil
    ) {
        self.slotID = slotID
        self.profile = profile
        self.permission = permission
        self.guardPolicy = guardPolicy
        self.broker = broker
        self.bleQueue = bleQueue
        self.logger = logger
        super.init()
    }

    // MARK: - BLELinkSessionProtocol Properties

    public var state: BLELinkSessionState {
        lock.lock()
        defer { lock.unlock() }
        return _state
    }

    public var connectedPeripheralID: UUID? {
        lock.lock()
        defer { lock.unlock() }
        return _connectedPeripheralID
    }

    public var connectedPeripheralName: String? {
        lock.lock()
        defer { lock.unlock() }
        return _connectedPeripheralName
    }

    public var discoveredCharacteristics: [String: [String]] {
        lock.lock()
        defer { lock.unlock() }
        return _discoveredCharacteristics
    }

    public var onStateChanged: (@Sendable (BLELinkSessionState) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onStateChanged
        }
        set {
            lock.lock()
            _onStateChanged = newValue
            lock.unlock()
        }
    }

    public var onCharacteristicsDiscovered: (@Sendable ([String: [String]]) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onCharacteristicsDiscovered
        }
        set {
            lock.lock()
            _onCharacteristicsDiscovered = newValue
            lock.unlock()
        }
    }

    public var onValueReceived: (@Sendable (_ characteristicUUID: String, _ data: Data) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onValueReceived
        }
        set {
            lock.lock()
            _onValueReceived = newValue
            lock.unlock()
        }
    }

    public var onWriteFailure: (@Sendable (_ characteristicUUID: String, _ errorMessage: String) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onWriteFailure
        }
        set {
            lock.lock()
            _onWriteFailure = newValue
            lock.unlock()
        }
    }

    public var onLog: (@Sendable (String) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onLog
        }
        set {
            lock.lock()
            _onLog = newValue
            lock.unlock()
        }
    }

    // MARK: - Combine & AsyncStream Publishers

    public var statePublisher: AnyPublisher<BLELinkSessionState, Never> {
        stateSubject.eraseToAnyPublisher()
    }

    public func stateStream() -> AsyncStream<BLELinkSessionState> {
        AsyncStream { continuation in
            let streamID = UUID()
            lock.lock()
            let current = _state
            stateContinuations[streamID] = continuation
            lock.unlock()

            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.stateContinuations.removeValue(forKey: streamID)
                self.lock.unlock()
            }
        }
    }

    // MARK: - BLELinkSessionProtocol Methods

    public func connect(peripheralID: UUID) async throws {
        try await connect(peripheralID: peripheralID, mode: .interactive())
    }

    public func connect(peripheralID: UUID, mode: BLELinkConnectMode) async throws {
        if Task.isCancelled {
            throw BLERadioError.cancelled
        }

        guard let broker else {
            throw BLERadioError.bluetoothUnavailable("Radio broker unavailable")
        }

        guard broker.bluetoothAvailable else {
            let reason = broker.bluetoothStateDescription
            updateState(.bluetoothUnavailable(reason))
            throw BLERadioError.bluetoothUnavailable(reason)
        }

        guard !isInvalidated, broker.isCurrentSession(self, for: slotID) else {
            throw BLERadioError.cancelled
        }

        if let discovered = broker.cachedDiscoveredPeripheral(id: peripheralID) {
            let check = DeviceLeaseTable.isPeripheral(discovered, eligibleFor: slotID, profile: profile)
            if !check.eligible {
                let reason = check.exclusionReason ?? "Excluded peripheral"
                updateState(.failed(reason: reason))
                throw BLERadioError.excludedPeripheral(reason: reason)
            }
        }

        cleanupPriorAttemptForTargetSwitch(newPeripheralID: peripheralID, broker: broker)

        guard broker.acquireLease(peripheralID: peripheralID, for: slotID, sessionID: sessionID) else {
            if isInvalidated || !broker.isCurrentSession(self, for: slotID) {
                throw BLERadioError.cancelled
            }
            let holder = broker.leaseHolder(for: peripheralID)
            let err = BLERadioError.leaseDenied(peripheralID: peripheralID, heldBy: holder)
            updateState(.failed(reason: err.localizedDescription))
            throw err
        }

        guard let peripheral = broker.resolveCBPeripheral(for: peripheralID) else {
            broker.releaseLease(peripheralID: peripheralID, for: slotID, sessionID: sessionID)
            let err = BLERadioError.peripheralNotFound(peripheralID)
            updateState(.failed(reason: err.localizedDescription))
            throw err
        }

        let displayName = broker.cachedDiscoveredPeripheral(id: peripheralID)?.name
            ?? peripheral.name
            ?? peripheralID.uuidString

        guard let token = beginNewAttempt(peripheralID: peripheralID, peripheralName: displayName, mode: mode) else {
            broker.releaseLease(peripheralID: peripheralID, for: slotID, sessionID: sessionID)
            throw BLERadioError.cancelled
        }

        do {
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: BLERadioError.cancelled)
                        return
                    }

                    lock.lock()
                    guard !_invalidated, attemptToken == token, targetPeripheralID == peripheralID else {
                        lock.unlock()
                        continuation.resume(throwing: BLERadioError.cancelled)
                        return
                    }
                    connectContinuation = continuation
                    lock.unlock()

                    bleQueue.async { [weak self] in
                        self?.startConnectOnQueue(peripheralID: peripheralID, token: token, mode: mode)
                    }
                }
            } onCancel: { [weak self] in
                self?.cancelAttemptIfMatching(token: token)
            }
        } catch {
            if case BLERadioError.cancelled = error {
                cancelAttemptIfMatching(token: token)
                broker.releaseLease(peripheralID: peripheralID, for: slotID, sessionID: sessionID)
            }
            throw error
        }
    }

    public func disconnect() {
        lock.lock()
        attemptToken &+= 1
        let previousID = targetPeripheralID ?? _connectedPeripheralID
        targetPeripheralID = nil
        _connectedPeripheralID = nil
        _connectedPeripheralName = nil
        _discoveredCharacteristics = [:]
        let pending = connectContinuation
        connectContinuation = nil
        let shouldResetToIdle: Bool
        if case .bluetoothUnavailable = _state {
            shouldResetToIdle = false
        } else {
            shouldResetToIdle = true
        }
        lock.unlock()

        if let previousID {
            broker?.releaseLease(peripheralID: previousID, for: slotID, sessionID: sessionID)
        }

        pending?.resume(throwing: BLERadioError.cancelled)

        if shouldResetToIdle {
            updateState(.idle)
        }

        bleQueue.async { [weak self] in
            self?.teardownOnQueue(peripheralID: previousID, releaseLease: false)
        }
    }

    public func write(_ data: Data, auditFrame: Data?, to characteristicUUID: String?) throws {
        let normalizedData = data.startIndex == 0 ? data : Data(data)
        let normalizedAuditFrame = auditFrame.map { $0.startIndex == 0 ? $0 : Data($0) }
        let validationResult = guardPolicy.validateOutbound(normalizedAuditFrame ?? normalizedData, permission: permission)
        if case .rejected(let reason) = validationResult {
            let targetLabel = characteristicUUID ?? profile.writeCharacteristicUUIDs.first ?? "unknown"
            emitWriteFailure(characteristicUUID: targetLabel, message: reason)
            emitLog("Write rejected by policy (\(guardPolicy.policyID)): \(reason)")
            throw BLERadioError.commandRejected(reason: reason)
        }

        lock.lock()
        let isConnected = _state.isConnected
        let currentToken = attemptToken
        let discoveredMap = _discoveredCharacteristics
        lock.unlock()

        guard isConnected else {
            let targetLabel = characteristicUUID ?? profile.writeCharacteristicUUIDs.first ?? "unknown"
            emitWriteFailure(characteristicUUID: targetLabel, message: "Session is not connected")
            throw BLERadioError.notConnected
        }

        let resolvedCharUUID = resolveWriteCharacteristicUUID(
            explicit: characteristicUUID,
            discoveredMap: discoveredMap
        )
        guard let targetUUID = resolvedCharUUID else {
            let requested = characteristicUUID ?? profile.writeCharacteristicUUIDs.first ?? "unspecified"
            emitWriteFailure(characteristicUUID: requested, message: "Write characteristic \(requested) not found")
            throw BLERadioError.characteristicNotFound(requested)
        }

        bleQueue.async { [weak self] in
            self?.enqueueWriteOnQueue(
                data: normalizedData,
                characteristicUUID: targetUUID,
                expectedToken: currentToken
            )
        }
    }

    public func readValue(characteristicUUID: String) {
        let normalized = BLERadioUUID.normalize(characteristicUUID)
        lock.lock()
        let currentToken = attemptToken
        lock.unlock()

        bleQueue.async { [weak self] in
            guard let self, self.isCurrentOnQueue(token: currentToken),
                  let peripheral = self.activePeripheral,
                  let characteristic = self.findCharacteristicOnQueue(normalized) else {
                return
            }
            peripheral.readValue(for: characteristic)
        }
    }

    public func setNotifyEnabled(_ enabled: Bool, characteristicUUID: String) {
        let normalized = BLERadioUUID.normalize(characteristicUUID)
        lock.lock()
        let currentToken = attemptToken
        lock.unlock()

        bleQueue.async { [weak self] in
            guard let self, self.isCurrentOnQueue(token: currentToken),
                  let peripheral = self.activePeripheral,
                  let characteristic = self.findCharacteristicOnQueue(normalized) else {
                return
            }
            peripheral.setNotifyValue(enabled, for: characteristic)
        }
    }

    // MARK: - Broker Routing Hooks (called on bleQueue)

    internal func matchesTargetOnQueue(_ peripheralID: UUID) -> Bool {
        lock.lock()
        let matches = (targetPeripheralID == peripheralID || _connectedPeripheralID == peripheralID)
        lock.unlock()
        return matches
    }

    internal func handleCentralDidConnectOnQueue(_ peripheral: CBPeripheral) {
        guard isActivePeripheralOnQueue(peripheral.identifier) else {
            return
        }
        if case .awaitPowerOn(let postConnectTimeoutSeconds) = activeConnectMode {
            let displayName = broker?.cachedDiscoveredPeripheral(id: peripheral.identifier)?.name
                ?? peripheral.name
                ?? peripheral.identifier.uuidString
            updateState(.connecting(peripheralName: displayName, peripheralID: peripheral.identifier))
            scheduleConnectTimeoutOnQueue(
                peripheralID: peripheral.identifier,
                token: queueToken,
                timeoutSeconds: postConnectTimeoutSeconds
            )
        }
        emitLog("Connected to peripheral \(peripheral.identifier.uuidString); discovering services")
        peripheral.delegate = self
        peripheral.discoverServices(nil)
    }

    internal func handleCentralDidFailToConnectOnQueue(_ peripheral: CBPeripheral, error: Error?) {
        guard isActivePeripheralOnQueue(peripheral.identifier) else {
            return
        }
        let reason = error?.localizedDescription ?? "Connection failed"
        failAttemptOnQueue(
            token: queueToken,
            peripheralID: peripheral.identifier,
            state: .failed(reason: reason),
            error: BLERadioError.connectionFailed(reason)
        )
    }

    internal func handleCentralDidDisconnectOnQueue(_ peripheral: CBPeripheral, error: Error?) {
        guard isActivePeripheralOnQueue(peripheral.identifier) else {
            return
        }
        let reason = error?.localizedDescription ?? "Peripheral disconnected"
        let wasConnected: Bool
        lock.lock()
        wasConnected = _state.isConnected
        lock.unlock()

        let nextState: BLELinkSessionState = wasConnected
            ? .reconnecting(reason: reason)
            : .failed(reason: reason)

        failAttemptOnQueue(
            token: queueToken,
            peripheralID: peripheral.identifier,
            state: nextState,
            error: BLERadioError.connectionFailed(reason)
        )
    }

    internal func handleBluetoothUnavailableOnQueue(_ description: String) {
        lock.lock()
        let currentToken = attemptToken
        let previousID = targetPeripheralID ?? _connectedPeripheralID
        lock.unlock()

        failAttemptOnQueue(
            token: currentToken,
            peripheralID: previousID,
            state: .bluetoothUnavailable(description),
            error: BLERadioError.bluetoothUnavailable(description)
        )
    }

    // MARK: - CBPeripheralDelegate (runs on bleQueue)

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard isActivePeripheralOnQueue(peripheral.identifier) else {
            return
        }
        let token = queueToken

        if let error {
            failAttemptOnQueue(
                token: token,
                peripheralID: peripheral.identifier,
                state: .failed(reason: error.localizedDescription),
                error: BLERadioError.connectionFailed(error.localizedDescription)
            )
            return
        }

        let services = peripheral.services ?? []
        let discoveredServiceStrings = services.map { $0.uuid.uuidString }

        if let rejectionReason = DeviceLeaseTable.validateDiscoveredServices(
            discoveredServiceStrings,
            for: slotID,
            profile: profile
        ) {
            emitLog("Post-connect service violation: \(rejectionReason)")
            failAttemptOnQueue(
                token: token,
                peripheralID: peripheral.identifier,
                state: .failed(reason: rejectionReason),
                error: BLERadioError.excludedPeripheral(reason: rejectionReason)
            )
            return
        }

        let prioritizedServices = prioritizeServices(services)
        if prioritizedServices.isEmpty {
            if !profile.serviceUUIDs.isEmpty {
                let expected = profile.serviceUUIDs.joined(separator: ", ")
                failAttemptOnQueue(
                    token: token,
                    peripheralID: peripheral.identifier,
                    state: .failed(reason: "Required service(s) \(expected) not found"),
                    error: BLERadioError.serviceNotFound(expected)
                )
            } else {
                scheduleGATTSettleOnQueue(token: token)
            }
            return
        }

        pendingServiceUUIDs = Set(prioritizedServices.map { BLERadioUUID.normalize($0.uuid.uuidString) })
        for service in prioritizedServices {
            peripheral.discoverCharacteristics(nil, for: service)
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        guard isActivePeripheralOnQueue(peripheral.identifier) else {
            return
        }
        let token = queueToken
        let serviceKey = BLERadioUUID.normalize(service.uuid.uuidString)

        if let error {
            emitLog("Characteristic discovery error for service \(serviceKey): \(error.localizedDescription)")
        } else {
            let chars = service.characteristics ?? []
            var charKeys: [String] = []
            for characteristic in chars {
                let charKey = BLERadioUUID.normalize(characteristic.uuid.uuidString)
                charKeys.append(charKey)
                characteristicsByUUID[charKey] = characteristic

                let supportsWNR = characteristic.properties.contains(.writeWithoutResponse)
                let supportsWR = characteristic.properties.contains(.write)
                if supportsWNR || supportsWR {
                    let initialMode: BLEWriteMode = supportsWNR ? .withoutResponse : .withResponse
                    writeMonitorsByChar[charKey] = SilentWriteModeMonitor(
                        initialMode: initialMode,
                        supportsWithoutResponse: supportsWNR,
                        supportsWithResponse: supportsWR,
                        timeoutSeconds: profile.silentWriteFlipTimeoutSeconds
                    )
                }
            }
            characteristicKeysByService[serviceKey] = charKeys
        }

        pendingServiceUUIDs.remove(serviceKey)
        if pendingServiceUUIDs.isEmpty {
            completeCharacteristicDiscoveryOnQueue(peripheral: peripheral, token: token)
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard isActivePeripheralOnQueue(peripheral.identifier) else {
            return
        }
        let token = queueToken
        let charKey = BLERadioUUID.normalize(characteristic.uuid.uuidString)

        if let error {
            emitLog("Notify state update error for \(charKey): \(error.localizedDescription)")
        }

        pendingNotifyUUIDs.remove(charKey)
        if pendingNotifyUUIDs.isEmpty && !didFinishGATTSetup {
            notifyTimeoutWorkItem?.cancel()
            notifyTimeoutWorkItem = nil
            scheduleGATTSettleOnQueue(token: token)
        }
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard isActivePeripheralOnQueue(peripheral.identifier) else {
            return
        }
        let charKey = BLERadioUUID.normalize(characteristic.uuid.uuidString)

        if let error {
            emitLog("Read/notify error for \(charKey): \(error.localizedDescription)")
            return
        }

        guard let data = characteristic.value else { return }

        let now = ProcessInfo.processInfo.systemUptime
        for key in writeMonitorsByChar.keys {
            writeMonitorsByChar[key]?.recordInboundResponse(at: now)
        }
        for work in silentFlipWorkItemsByChar.values {
            work.cancel()
        }
        silentFlipWorkItemsByChar.removeAll()

        emitValueReceived(characteristicUUID: charKey, data: data)
    }

    public func peripheral(
        _ peripheral: CBPeripheral,
        didWriteValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard isActivePeripheralOnQueue(peripheral.identifier) else {
            return
        }
        let token = queueToken
        let charKey = BLERadioUUID.normalize(characteristic.uuid.uuidString)

        if awaitingPreSubscribeAuthUUID == charKey {
            awaitingPreSubscribeAuthUUID = nil
            authTimeoutWorkItem?.cancel()
            authTimeoutWorkItem = nil
            if let error {
                let message = "Pre-subscribe auth write failed: \(error.localizedDescription)"
                emitWriteFailure(characteristicUUID: charKey, message: message)
                failAttemptOnQueue(
                    token: token,
                    peripheralID: peripheral.identifier,
                    state: .failed(reason: message),
                    error: BLERadioError.connectionFailed(message)
                )
                return
            }
            subscribeToNotifyCharacteristicsOnQueue(peripheral: peripheral, token: token)
            return
        }

        writeQueue.didCompleteWriteWithResponse()
        if let error {
            emitWriteFailure(characteristicUUID: charKey, message: error.localizedDescription)
        }
        pumpWritesOnQueue(peripheral: peripheral, token: token)
    }

    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard isActivePeripheralOnQueue(peripheral.identifier) else {
            return
        }
        pumpWritesOnQueue(peripheral: peripheral, token: queueToken)
    }

    // MARK: - Private Attempt & GATT Lifecycle

    internal func cleanupPriorAttemptForTargetSwitch(newPeripheralID: UUID, broker: BLERadioBroker) {
        lock.lock()
        let previousID = targetPeripheralID ?? _connectedPeripheralID
        guard let previousID, previousID != newPeripheralID else {
            lock.unlock()
            return
        }
        attemptToken &+= 1
        targetPeripheralID = nil
        _connectedPeripheralID = nil
        _connectedPeripheralName = nil
        _discoveredCharacteristics = [:]
        let pending = connectContinuation
        connectContinuation = nil
        lock.unlock()

        broker.releaseLease(peripheralID: previousID, for: slotID, sessionID: sessionID)
        pending?.resume(throwing: BLERadioError.cancelled)

        bleQueue.async { [weak self] in
            self?.teardownOnQueue(peripheralID: previousID, releaseLease: false)
        }
    }

    internal func markInvalidated() {
        lock.lock()
        _invalidated = true
        lock.unlock()
    }

    private var isInvalidated: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _invalidated
    }

    internal func beginNewAttempt(
        peripheralID: UUID,
        peripheralName: String,
        mode: BLELinkConnectMode = .interactive()
    ) -> UInt64? {
        lock.lock()
        guard !_invalidated else {
            lock.unlock()
            return nil
        }
        let previousContinuation = connectContinuation
        connectContinuation = nil
        attemptToken &+= 1
        let token = attemptToken
        targetPeripheralID = peripheralID
        _connectedPeripheralID = nil
        _connectedPeripheralName = nil
        _discoveredCharacteristics = [:]
        lock.unlock()

        previousContinuation?.resume(throwing: BLERadioError.cancelled)
        switch mode {
        case .interactive:
            updateState(.connecting(peripheralName: peripheralName, peripheralID: peripheralID))
        case .awaitPowerOn:
            updateState(.awaitingPowerOn(peripheralName: peripheralName, peripheralID: peripheralID))
        }
        return token
    }

    private func cancelAttemptIfMatching(token: UInt64) {
        lock.lock()
        guard attemptToken == token else {
            lock.unlock()
            return
        }
        attemptToken &+= 1
        let previousID = targetPeripheralID ?? _connectedPeripheralID
        targetPeripheralID = nil
        _connectedPeripheralID = nil
        _connectedPeripheralName = nil
        _discoveredCharacteristics = [:]
        let pending = connectContinuation
        connectContinuation = nil
        lock.unlock()

        if let previousID {
            broker?.releaseLease(peripheralID: previousID, for: slotID, sessionID: sessionID)
        }

        pending?.resume(throwing: BLERadioError.cancelled)
        updateState(.idle)

        bleQueue.async { [weak self] in
            self?.teardownOnQueue(peripheralID: previousID, releaseLease: false)
        }
    }

    private func startConnectOnQueue(peripheralID: UUID, token: UInt64, mode: BLELinkConnectMode) {
        guard !isInvalidated, currentAttemptToken() == token else {
            return
        }
        guard let peripheral = broker?.resolveCBPeripheral(for: peripheralID) else {
            failAttemptOnQueue(
                token: token,
                peripheralID: peripheralID,
                state: .failed(reason: "Peripheral \(peripheralID.uuidString) unavailable"),
                error: BLERadioError.peripheralNotFound(peripheralID)
            )
            return
        }

        cancelAllTimersOnQueue()
        writeQueue.clear()
        writeMonitorsByChar.removeAll()
        characteristicsByUUID.removeAll()
        characteristicKeysByService.removeAll()
        pendingServiceUUIDs.removeAll()
        awaitingPreSubscribeAuthUUID = nil
        pendingNotifyUUIDs.removeAll()
        didFinishGATTSetup = false

        queueToken = token
        activeConnectMode = mode
        activePeripheral = peripheral
        peripheral.delegate = self

        if case .interactive(let timeoutSeconds) = mode {
            scheduleConnectTimeoutOnQueue(
                peripheralID: peripheralID,
                token: token,
                timeoutSeconds: timeoutSeconds
            )
        }

        broker?.requestConnectOnQueue(peripheralID: peripheralID, sessionID: sessionID)
    }

    private func scheduleConnectTimeoutOnQueue(
        peripheralID: UUID,
        token: UInt64,
        timeoutSeconds: TimeInterval
    ) {
        connectTimeoutWorkItem?.cancel()
        let boundedTimeout = max(1.0, timeoutSeconds)
        let timeoutWork = DispatchWorkItem { [weak self] in
            guard let self, self.isCurrentOnQueue(token: token) else { return }
            self.failAttemptOnQueue(
                token: token,
                peripheralID: peripheralID,
                state: .failed(reason: "Connection timed out"),
                error: BLERadioError.connectionTimeout
            )
        }
        connectTimeoutWorkItem = timeoutWork
        bleQueue.asyncAfter(deadline: .now() + boundedTimeout, execute: timeoutWork)
    }

    private func prioritizeServices(_ services: [CBService]) -> [CBService] {
        if profile.serviceUUIDs.isEmpty {
            return services
        }

        var ordered: [CBService] = []
        var includedIDs = Set<String>()

        for targetUUID in profile.serviceUUIDs {
            if let match = services.first(where: { BLERadioUUID.matches($0.uuid.uuidString, targetUUID) }) {
                let norm = BLERadioUUID.normalize(match.uuid.uuidString)
                if includedIDs.insert(norm).inserted {
                    ordered.append(match)
                }
            }
        }

        if let authServiceUUID = profile.preSubscribeAuthWrite?.serviceUUID,
           let authMatch = services.first(where: { BLERadioUUID.matches($0.uuid.uuidString, authServiceUUID) }) {
            let norm = BLERadioUUID.normalize(authMatch.uuid.uuidString)
            if includedIDs.insert(norm).inserted {
                ordered.append(authMatch)
            }
        }

        if !profile.readCharacteristicUUIDs.isEmpty {
            for service in services {
                let norm = BLERadioUUID.normalize(service.uuid.uuidString)
                if norm == "1800", includedIDs.insert(norm).inserted {
                    ordered.append(service)
                }
            }
        }

        return ordered
    }

    private func completeCharacteristicDiscoveryOnQueue(peripheral: CBPeripheral, token: UInt64) {
        guard isCurrentOnQueue(token: token) else { return }

        let snapshot = characteristicKeysByService
        lock.lock()
        if attemptToken == token {
            _discoveredCharacteristics = snapshot
        }
        lock.unlock()

        for readUUID in profile.readCharacteristicUUIDs {
            if let char = findCharacteristicOnQueue(BLERadioUUID.normalize(readUUID)) {
                peripheral.readValue(for: char)
            }
        }

        if let preAuth = profile.preSubscribeAuthWrite,
           let authChar = findCharacteristicOnQueue(BLERadioUUID.normalize(preAuth.characteristicUUID)) {
            let authCharKey = BLERadioUUID.normalize(authChar.uuid.uuidString)
            emitLog("Executing pre-subscribe write on \(authCharKey)")
            let writeType: CBCharacteristicWriteType = preAuth.writeWithResponse ? .withResponse : .withoutResponse
            let payload = preAuth.payload.startIndex == 0 ? preAuth.payload : Data(preAuth.payload)
            peripheral.writeValue(payload, for: authChar, type: writeType)

            if preAuth.writeWithResponse {
                awaitingPreSubscribeAuthUUID = authCharKey
                let authTimeout = DispatchWorkItem { [weak self] in
                    guard let self, self.isCurrentOnQueue(token: token) else { return }
                    guard self.awaitingPreSubscribeAuthUUID == authCharKey else { return }
                    self.awaitingPreSubscribeAuthUUID = nil
                    self.emitLog("Pre-subscribe auth write confirmation timed out; proceeding to notify subscription")
                    self.subscribeToNotifyCharacteristicsOnQueue(peripheral: peripheral, token: token)
                }
                authTimeoutWorkItem = authTimeout
                bleQueue.asyncAfter(deadline: .now() + 2.0, execute: authTimeout)
                return
            }
        }

        subscribeToNotifyCharacteristicsOnQueue(peripheral: peripheral, token: token)
    }

    private func subscribeToNotifyCharacteristicsOnQueue(peripheral: CBPeripheral, token: UInt64) {
        guard isCurrentOnQueue(token: token) else { return }

        var pending = Set<String>()
        for notifyUUID in profile.notifyCharacteristicUUIDs {
            let normalized = BLERadioUUID.normalize(notifyUUID)
            guard let char = findCharacteristicOnQueue(normalized) else { continue }
            if char.isNotifying {
                continue
            }
            pending.insert(BLERadioUUID.normalize(char.uuid.uuidString))
            peripheral.setNotifyValue(true, for: char)
        }

        pendingNotifyUUIDs = pending
        if pending.isEmpty {
            scheduleGATTSettleOnQueue(token: token)
        } else {
            let notifyTimeout = DispatchWorkItem { [weak self] in
                guard let self, self.isCurrentOnQueue(token: token) else { return }
                guard !self.didFinishGATTSetup else { return }
                self.pendingNotifyUUIDs.removeAll()
                self.scheduleGATTSettleOnQueue(token: token)
            }
            notifyTimeoutWorkItem = notifyTimeout
            bleQueue.asyncAfter(deadline: .now() + 3.0, execute: notifyTimeout)
        }
    }

    private func scheduleGATTSettleOnQueue(token: UInt64) {
        guard isCurrentOnQueue(token: token), !didFinishGATTSetup else { return }
        didFinishGATTSetup = true

        let delay = max(0, profile.gattSettleDelaySeconds)
        if delay > 0 {
            let settle = DispatchWorkItem { [weak self] in
                guard let self, self.isCurrentOnQueue(token: token) else { return }
                self.finalizeConnectionOnQueue(token: token)
            }
            settleWorkItem = settle
            bleQueue.asyncAfter(deadline: .now() + delay, execute: settle)
        } else {
            finalizeConnectionOnQueue(token: token)
        }
    }

    private func finalizeConnectionOnQueue(token: UInt64) {
        guard isCurrentOnQueue(token: token), let peripheral = activePeripheral else { return }
        connectTimeoutWorkItem?.cancel()
        connectTimeoutWorkItem = nil

        let peripheralID = peripheral.identifier
        let resolvedName = broker?.cachedDiscoveredPeripheral(id: peripheralID)?.name
            ?? peripheral.name
            ?? peripheralID.uuidString

        lock.lock()
        guard !_invalidated, attemptToken == token else {
            lock.unlock()
            return
        }
        _connectedPeripheralID = peripheralID
        _connectedPeripheralName = resolvedName
        let charsSnapshot = _discoveredCharacteristics
        let continuation = connectContinuation
        connectContinuation = nil
        lock.unlock()

        updateState(.connected(peripheralName: resolvedName, peripheralID: peripheralID))
        emitCharacteristicsDiscovered(charsSnapshot)
        emitLog("Session ready for \(resolvedName)")
        continuation?.resume(returning: ())
    }

    private func enqueueWriteOnQueue(data: Data, characteristicUUID: String, expectedToken: UInt64) {
        guard isCurrentOnQueue(token: expectedToken), let peripheral = activePeripheral else {
            return
        }
        let charKey = BLERadioUUID.normalize(characteristicUUID)
        guard let characteristic = findCharacteristicOnQueue(charKey) else {
            emitWriteFailure(characteristicUUID: charKey, message: "Characteristic \(charKey) unavailable")
            return
        }

        let monitorMode = writeMonitorsByChar[charKey]?.currentMode
        let preferredMode: BLEWriteMode
        if let monitorMode {
            preferredMode = monitorMode
        } else if characteristic.properties.contains(.writeWithoutResponse) {
            preferredMode = .withoutResponse
        } else {
            preferredMode = .withResponse
        }

        let cbType: CBCharacteristicWriteType = (preferredMode == .withoutResponse) ? .withoutResponse : .withResponse
        let maxWriteLen = peripheral.maximumWriteValueLength(for: cbType)

        writeQueue.enqueue(
            data: data,
            characteristicUUID: charKey,
            preferredMode: preferredMode,
            negotiatedMaxWriteLength: maxWriteLen
        )
        pumpWritesOnQueue(peripheral: peripheral, token: expectedToken)
    }

    private func pumpWritesOnQueue(peripheral: CBPeripheral, token: UInt64) {
        guard isCurrentOnQueue(token: token) else { return }

        while !writeQueue.isEmpty {
            let headCharUUID = writeQueue.packets.first?.characteristicUUID
            let modeOverride = headCharUUID.flatMap { writeMonitorsByChar[$0]?.currentMode }

            guard let next = writeQueue.nextChunk(
                canSendWriteWithoutResponse: peripheral.canSendWriteWithoutResponse,
                modeOverride: modeOverride
            ) else {
                break
            }

            guard let characteristic = findCharacteristicOnQueue(next.characteristicUUID) else {
                emitWriteFailure(
                    characteristicUUID: next.characteristicUUID,
                    message: "Characteristic \(next.characteristicUUID) missing during transmit"
                )
                continue
            }

            let cbType: CBCharacteristicWriteType = (next.mode == .withoutResponse) ? .withoutResponse : .withResponse
            peripheral.writeValue(next.chunk, for: characteristic, type: cbType)
            scheduleSilentFlipCheckOnQueue(charKey: next.characteristicUUID, token: token)

            if next.mode == .withResponse {
                break
            }
        }
    }

    internal func scheduleSilentFlipCheckOnQueue(charKey: String, token: UInt64) {
        guard let monitor = writeMonitorsByChar[charKey], monitor.canFlip else {
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        writeMonitorsByChar[charKey]?.recordWriteSent(at: now)

        if silentFlipWorkItemsByChar[charKey] != nil {
            return
        }

        let delay = max(0.05, profile.silentWriteFlipTimeoutSeconds)
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.isCurrentOnQueue(token: token) else { return }
            self.silentFlipWorkItemsByChar.removeValue(forKey: charKey)
            let checkUptime = ProcessInfo.processInfo.systemUptime
            if let flippedMode = self.writeMonitorsByChar[charKey]?.evaluateTimeout(at: checkUptime) {
                self.emitLog("Silent write timeout on \(charKey); flipped write mode to \(flippedMode.rawValue)")
                if let peripheral = self.activePeripheral {
                    self.pumpWritesOnQueue(peripheral: peripheral, token: token)
                }
            }
        }
        silentFlipWorkItemsByChar[charKey] = work
        bleQueue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func failAttemptOnQueue(
        token: UInt64,
        peripheralID: UUID?,
        state nextState: BLELinkSessionState,
        error: Error
    ) {
        lock.lock()
        guard attemptToken == token else {
            lock.unlock()
            return
        }
        attemptToken &+= 1
        let resolvedID = peripheralID ?? targetPeripheralID ?? _connectedPeripheralID
        targetPeripheralID = nil
        _connectedPeripheralID = nil
        _connectedPeripheralName = nil
        _discoveredCharacteristics = [:]
        let continuation = connectContinuation
        connectContinuation = nil
        lock.unlock()

        teardownOnQueue(peripheralID: resolvedID, releaseLease: true)
        updateState(nextState)
        continuation?.resume(throwing: error)
    }

    private func teardownOnQueue(peripheralID: UUID?, releaseLease: Bool) {
        cancelAllTimersOnQueue()
        writeQueue.clear()
        writeMonitorsByChar.removeAll()
        characteristicsByUUID.removeAll()
        characteristicKeysByService.removeAll()
        pendingServiceUUIDs.removeAll()
        awaitingPreSubscribeAuthUUID = nil
        pendingNotifyUUIDs.removeAll()
        didFinishGATTSetup = false

        if let activePeripheral {
            activePeripheral.delegate = nil
        }
        activePeripheral = nil

        if let peripheralID {
            broker?.requestDisconnectOnQueue(peripheralID: peripheralID, sessionID: sessionID)
            if releaseLease {
                broker?.releaseLease(peripheralID: peripheralID, for: slotID, sessionID: sessionID)
            }
        }
    }

    internal func cancelAllTimersOnQueue() {
        connectTimeoutWorkItem?.cancel()
        connectTimeoutWorkItem = nil
        authTimeoutWorkItem?.cancel()
        authTimeoutWorkItem = nil
        notifyTimeoutWorkItem?.cancel()
        notifyTimeoutWorkItem = nil
        settleWorkItem?.cancel()
        settleWorkItem = nil
        for work in silentFlipWorkItemsByChar.values {
            work.cancel()
        }
        silentFlipWorkItemsByChar.removeAll()
    }

    // MARK: - Helpers

    private func currentAttemptToken() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return attemptToken
    }

    private func isCurrentOnQueue(token: UInt64) -> Bool {
        !isInvalidated && queueToken == token && currentAttemptToken() == token
    }

    private func isActivePeripheralOnQueue(_ peripheralID: UUID) -> Bool {
        guard let activePeripheral, activePeripheral.identifier == peripheralID else {
            return false
        }
        return isCurrentOnQueue(token: queueToken)
    }

    private func findCharacteristicOnQueue(_ normalizedUUID: String) -> CBCharacteristic? {
        if let exact = characteristicsByUUID[normalizedUUID] {
            return exact
        }
        return characteristicsByUUID.first(where: { BLERadioUUID.matches($0.key, normalizedUUID) })?.value
    }

    private func resolveWriteCharacteristicUUID(
        explicit: String?,
        discoveredMap: [String: [String]]
    ) -> String? {
        let allDiscovered = discoveredMap.values.flatMap { $0 }
        if let explicit {
            let norm = BLERadioUUID.normalize(explicit)
            if let match = allDiscovered.first(where: { BLERadioUUID.matches($0, norm) }) {
                return match
            }
            return nil
        }
        for preferred in profile.writeCharacteristicUUIDs {
            if let match = allDiscovered.first(where: { BLERadioUUID.matches($0, preferred) }) {
                return match
            }
        }
        return nil
    }

    private func updateState(_ newState: BLELinkSessionState) {
        lock.lock()
        if _state == newState {
            lock.unlock()
            return
        }
        _state = newState
        let callback = _onStateChanged
        let continuations = Array(stateContinuations.values)
        lock.unlock()

        stateSubject.send(newState)
        callback?(newState)
        for continuation in continuations {
            continuation.yield(newState)
        }
    }

    private func emitCharacteristicsDiscovered(_ characteristics: [String: [String]]) {
        lock.lock()
        let callback = _onCharacteristicsDiscovered
        lock.unlock()
        callback?(characteristics)
    }

    private func emitValueReceived(characteristicUUID: String, data: Data) {
        lock.lock()
        let callback = _onValueReceived
        lock.unlock()
        callback?(characteristicUUID, data)
    }

    private func emitWriteFailure(characteristicUUID: String, message: String) {
        lock.lock()
        let callback = _onWriteFailure
        lock.unlock()
        callback?(characteristicUUID, message)
    }

    private func emitLog(_ message: String) {
        logger?.log(message, category: "BLE.\(slotID.rawValue)")
        lock.lock()
        let callback = _onLog
        lock.unlock()
        callback?(message)
    }
}
