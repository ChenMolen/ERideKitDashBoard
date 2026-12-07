import Combine
import ERideDomain
import Foundation

/// Deterministic offline mock implementation of `BLERadioBrokerProtocol` for unit & E2E verification.
public final class MockBLERadioBroker: BLERadioBrokerProtocol, @unchecked Sendable {
    private let lock = NSLock()
    public let leaseTable = DeviceLeaseTable()
    private var scanScheduler = BLEScanScheduler()

    private var _bluetoothAvailable: Bool
    private var _bluetoothStateDescription: String
    private var _discoveredByID: [UUID: BLEDiscoveredPeripheral] = [:]
    private var _systemConnectedPeripherals: [BLEDiscoveredPeripheral] = []
    private var _simulatedServicesByID: [UUID: [String]] = [:]
    private var _simulatedCharacteristicsByID: [UUID: [String: [String]]] = [:]
    private var _supportsBothWriteModesByID: [UUID: Bool] = [:]
    private var _sessionsBySlot: [BLESlotID: MockBLELinkSession] = [:]
    private var _leaseOwnersByPeripheral: [UUID: UUID] = [:]
    private var _scanPlanHistory: [BLEScanPlan] = []

    private var _onDiscoveredPeripheralsChanged: (@Sendable ([BLEDiscoveredPeripheral]) -> Void)?
    private var _onBluetoothStateChanged: (@Sendable (_ available: Bool, _ description: String) -> Void)?

    private let discoveredSubject: CurrentValueSubject<[BLEDiscoveredPeripheral], Never>
    private let bluetoothStateSubject: CurrentValueSubject<(available: Bool, description: String), Never>
    private var discoveredContinuations: [UUID: AsyncStream<[BLEDiscoveredPeripheral]>.Continuation] = [:]

    public init(
        bluetoothAvailable: Bool = true,
        bluetoothStateDescription: String = "Bluetooth Powered On"
    ) {
        self._bluetoothAvailable = bluetoothAvailable
        self._bluetoothStateDescription = bluetoothStateDescription
        self.discoveredSubject = CurrentValueSubject([])
        self.bluetoothStateSubject = CurrentValueSubject((bluetoothAvailable, bluetoothStateDescription))
    }

    // MARK: - BLERadioBrokerProtocol Properties

    public var bluetoothAvailable: Bool {
        lock.lock()
        defer { lock.unlock() }
        return _bluetoothAvailable
    }

    public var bluetoothStateDescription: String {
        lock.lock()
        defer { lock.unlock() }
        return _bluetoothStateDescription
    }

    public var discoveredPeripherals: [BLEDiscoveredPeripheral] {
        lock.lock()
        let snapshot = Self.sortedPeripherals(_discoveredByID.values)
        lock.unlock()
        return snapshot
    }

    public var onDiscoveredPeripheralsChanged: (@Sendable ([BLEDiscoveredPeripheral]) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onDiscoveredPeripheralsChanged
        }
        set {
            lock.lock()
            _onDiscoveredPeripheralsChanged = newValue
            lock.unlock()
        }
    }

    public var onBluetoothStateChanged: (@Sendable (_ available: Bool, _ description: String) -> Void)? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return _onBluetoothStateChanged
        }
        set {
            lock.lock()
            _onBluetoothStateChanged = newValue
            lock.unlock()
        }
    }

    // MARK: - Combine & AsyncStream Publishers

    public var discoveredPeripheralsPublisher: AnyPublisher<[BLEDiscoveredPeripheral], Never> {
        discoveredSubject.eraseToAnyPublisher()
    }

    public var bluetoothStatePublisher: AnyPublisher<(available: Bool, description: String), Never> {
        bluetoothStateSubject.eraseToAnyPublisher()
    }

    public func discoveredPeripheralsStream() -> AsyncStream<[BLEDiscoveredPeripheral]> {
        AsyncStream { continuation in
            let streamID = UUID()
            lock.lock()
            let current = Self.sortedPeripherals(_discoveredByID.values)
            discoveredContinuations[streamID] = continuation
            lock.unlock()

            continuation.yield(current)
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.lock()
                self.discoveredContinuations.removeValue(forKey: streamID)
                self.lock.unlock()
            }
        }
    }

    // MARK: - BLERadioBrokerProtocol Methods

    public func startScan(for slot: BLESlotID, profile: BLELinkProfile, allowDuplicates: Bool) {
        lock.lock()
        let plan = scanScheduler.registerScan(for: slot, profile: profile, allowDuplicates: allowDuplicates)
        _scanPlanHistory.append(plan)
        lock.unlock()
    }

    public func stopScan(for slot: BLESlotID) {
        lock.lock()
        let plan = scanScheduler.unregisterScan(for: slot)
        _scanPlanHistory.append(plan)
        lock.unlock()
    }

    public func retrieveSystemConnectedPeripherals(serviceUUIDs: [String]) -> [BLEDiscoveredPeripheral] {
        guard bluetoothAvailable else { return [] }
        let normalizedTargets = Set(serviceUUIDs.map(BLERadioUUID.normalize))
        lock.lock()
        let connected = _systemConnectedPeripherals
        lock.unlock()

        if normalizedTargets.isEmpty {
            return connected
        }

        return connected.filter { peripheral in
            peripheral.advertisedServiceUUIDs.contains { adv in
                normalizedTargets.contains { BLERadioUUID.matches(adv, $0) }
            }
        }
    }

    public func acquireLease(peripheralID: UUID, for slot: BLESlotID) -> Bool {
        guard isEligibleForLease(peripheralID: peripheralID, slot: slot) else {
            return false
        }
        return leaseTable.acquireLease(peripheralID: peripheralID, for: slot)
    }

    public func releaseLease(peripheralID: UUID, for slot: BLESlotID) {
        lock.lock()
        leaseTable.releaseLease(peripheralID: peripheralID, for: slot)
        if leaseTable.leaseHolder(for: peripheralID) == nil {
            _leaseOwnersByPeripheral.removeValue(forKey: peripheralID)
        }
        lock.unlock()
    }

    internal func acquireLease(peripheralID: UUID, for slot: BLESlotID, sessionID: UUID) -> Bool {
        guard isEligibleForLease(peripheralID: peripheralID, slot: slot) else {
            return false
        }
        lock.lock()
        guard let activeSession = _sessionsBySlot[slot], activeSession.sessionID == sessionID else {
            lock.unlock()
            return false
        }
        let acquired = leaseTable.acquireLease(peripheralID: peripheralID, for: slot)
        if acquired {
            _leaseOwnersByPeripheral[peripheralID] = sessionID
        }
        lock.unlock()
        return acquired
    }

    internal func releaseLease(peripheralID: UUID, for slot: BLESlotID, sessionID: UUID) {
        lock.lock()
        if let owner = _leaseOwnersByPeripheral[peripheralID], owner != sessionID {
            lock.unlock()
            return
        }
        leaseTable.releaseLease(peripheralID: peripheralID, for: slot)
        if leaseTable.leaseHolder(for: peripheralID) == nil {
            _leaseOwnersByPeripheral.removeValue(forKey: peripheralID)
        }
        lock.unlock()
    }

    internal func isCurrentSession(_ session: MockBLELinkSession, for slot: BLESlotID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return _sessionsBySlot[slot]?.sessionID == session.sessionID
    }

    private func isEligibleForLease(peripheralID: UUID, slot: BLESlotID) -> Bool {
        if let discovered = cachedPeripheral(id: peripheralID) {
            if let _ = DeviceLeaseTable.validateDiscoveredServices(
                discovered.advertisedServiceUUIDs,
                for: slot,
                profile: BLELinkProfile(slotID: slot, pluginID: "mock.lease", serviceUUIDs: [])
            ) {
                return false
            }
        }
        return true
    }

    public func leaseHolder(for peripheralID: UUID) -> BLESlotID? {
        leaseTable.leaseHolder(for: peripheralID)
    }

    public func openSession(
        slot: BLESlotID,
        profile: BLELinkProfile,
        permission: BLELinkPermission,
        guardPolicy: any CommandGuardPolicy
    ) throws -> any BLELinkSessionProtocol {
        let session = MockBLELinkSession(
            slotID: slot,
            profile: profile,
            permission: permission,
            guardPolicy: guardPolicy,
            broker: self
        )

        lock.lock()
        let prior = _sessionsBySlot[slot]
        _sessionsBySlot[slot] = session
        lock.unlock()

        prior?.markInvalidated()
        prior?.disconnect()
        return session
    }

    public func invalidateSession(_ session: any BLELinkSessionProtocol, for slot: BLESlotID) {
        lock.lock()
        if let existing = _sessionsBySlot[slot], existing === session {
            _sessionsBySlot.removeValue(forKey: slot)
        }
        lock.unlock()
        (session as? MockBLELinkSession)?.markInvalidated()
        session.disconnect()
    }

    // MARK: - Test Inspection & Simulation API

    public var currentScanPlan: BLEScanPlan {
        lock.lock()
        defer { lock.unlock() }
        return scanScheduler.currentPlan()
    }

    public var scanPlanHistory: [BLEScanPlan] {
        lock.lock()
        defer { lock.unlock() }
        return _scanPlanHistory
    }

    public func activeScanSlots() -> [BLESlotID] {
        lock.lock()
        defer { lock.unlock() }
        return scanScheduler.activeSlots
    }

    public func session(for slot: BLESlotID) -> MockBLELinkSession? {
        lock.lock()
        defer { lock.unlock() }
        return _sessionsBySlot[slot]
    }

    public func discoveredPeripherals(for slot: BLESlotID, profile: BLELinkProfile) -> [BLEDiscoveredPeripheral] {
        lock.lock()
        let all = Self.sortedPeripherals(_discoveredByID.values)
        let scheduler = scanScheduler
        lock.unlock()
        return scheduler.filteredPeripherals(from: all, for: slot, profile: profile, leaseTable: leaseTable)
    }

    public func setBluetoothState(available: Bool, description: String) {
        lock.lock()
        _bluetoothAvailable = available
        _bluetoothStateDescription = description
        let callback = _onBluetoothStateChanged
        let sessions = Array(_sessionsBySlot.values)
        lock.unlock()

        bluetoothStateSubject.send((available, description))
        callback?(available, description)

        if !available {
            for session in sessions {
                session.handleBluetoothUnavailable(description: description)
            }
        }
    }

    public func simulateDiscover(_ peripheral: BLEDiscoveredPeripheral) {
        lock.lock()
        _discoveredByID[peripheral.id] = peripheral
        let snapshot = Self.sortedPeripherals(_discoveredByID.values)
        let callback = _onDiscoveredPeripheralsChanged
        let continuations = Array(discoveredContinuations.values)
        lock.unlock()

        discoveredSubject.send(snapshot)
        callback?(snapshot)
        for continuation in continuations {
            continuation.yield(snapshot)
        }
    }

    public func setSystemConnectedPeripherals(_ peripherals: [BLEDiscoveredPeripheral]) {
        let marked = peripherals.map { item -> BLEDiscoveredPeripheral in
            var copy = item
            copy.isSystemConnected = true
            return copy
        }
        lock.lock()
        _systemConnectedPeripherals = marked
        for item in marked where _discoveredByID[item.id] == nil {
            _discoveredByID[item.id] = item
        }
        lock.unlock()
    }

    public func setDiscoveredServices(_ services: [String], for peripheralID: UUID) {
        lock.lock()
        _simulatedServicesByID[peripheralID] = services
        lock.unlock()
    }

    public func setSimulatedCharacteristics(
        _ characteristics: [String: [String]],
        supportsBothWriteModes: Bool = true,
        for peripheralID: UUID
    ) {
        lock.lock()
        _simulatedCharacteristicsByID[peripheralID] = characteristics
        _supportsBothWriteModesByID[peripheralID] = supportsBothWriteModes
        lock.unlock()
    }

    internal func cachedPeripheral(id: UUID) -> BLEDiscoveredPeripheral? {
        lock.lock()
        defer { lock.unlock() }
        return _discoveredByID[id] ?? _systemConnectedPeripherals.first(where: { $0.id == id })
    }

    internal func simulatedServices(for id: UUID) -> [String]? {
        lock.lock()
        defer { lock.unlock() }
        return _simulatedServicesByID[id]
    }

    internal func simulatedCharacteristics(for id: UUID) -> ([String: [String]], Bool) {
        lock.lock()
        defer { lock.unlock() }
        let chars = _simulatedCharacteristicsByID[id] ?? [:]
        let both = _supportsBothWriteModesByID[id] ?? true
        return (chars, both)
    }

    private static func sortedPeripherals<S: Sequence>(_ items: S) -> [BLEDiscoveredPeripheral] where S.Element == BLEDiscoveredPeripheral {
        items.sorted { lhs, rhs in
            if lhs.rssi != rhs.rssi {
                return lhs.rssi > rhs.rssi
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }
}

/// Deterministic offline `BLELinkSessionProtocol` reusing `BLEWriteQueue` and `SilentWriteModeMonitor`.
public final class MockBLELinkSession: BLELinkSessionProtocol, @unchecked Sendable {
    public let slotID: BLESlotID
    public let permission: BLELinkPermission
    public let profile: BLELinkProfile
    public let guardPolicy: any CommandGuardPolicy
    public let sessionID = UUID()
    private weak var broker: MockBLERadioBroker?
    private let lock = NSLock()

    private var _state: BLELinkSessionState = .idle
    private var _invalidated: Bool = false
    private var _connectingPeripheralID: UUID?
    private var _connectedPeripheralID: UUID?
    private var _connectedPeripheralName: String?
    private var _discoveredCharacteristics: [String: [String]] = [:]
    private var _attemptToken: UInt64 = 0
    private var _lastConnectMode: BLELinkConnectMode?

    private var writeQueue = BLEWriteQueue(maxDepth: 24)
    private var writeMonitorsByChar: [String: SilentWriteModeMonitor] = [:]

    private var _onStateChanged: (@Sendable (BLELinkSessionState) -> Void)?
    private var _onCharacteristicsDiscovered: (@Sendable ([String: [String]]) -> Void)?
    private var _onValueReceived: (@Sendable (_ characteristicUUID: String, _ data: Data) -> Void)?
    private var _onWriteFailure: (@Sendable (_ characteristicUUID: String, _ errorMessage: String) -> Void)?
    private var _onLog: (@Sendable (String) -> Void)?

    private let stateSubject = CurrentValueSubject<BLELinkSessionState, Never>(.idle)
    private var stateContinuations: [UUID: AsyncStream<BLELinkSessionState>.Continuation] = [:]

    // MARK: - Configurable Simulation Properties
    private var _maxWriteLength: Int = 20
    private var _canSendWriteWithoutResponse: Bool = true
    private var _connectError: Error?
    private var _autoPumpWrites: Bool = true

    private func recordConnectMode(_ mode: BLELinkConnectMode) {
        lock.lock()
        _lastConnectMode = mode
        lock.unlock()
    }

    public var lastConnectMode: BLELinkConnectMode? {
        lock.lock()
        defer { lock.unlock() }
        return _lastConnectMode
    }

    public var maxWriteLength: Int {
        get { lock.lock(); defer { lock.unlock() }; return _maxWriteLength }
        set { lock.lock(); _maxWriteLength = newValue; lock.unlock() }
    }

    public var canSendWriteWithoutResponse: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _canSendWriteWithoutResponse }
        set { lock.lock(); _canSendWriteWithoutResponse = newValue; lock.unlock() }
    }

    public var connectError: Error? {
        get { lock.lock(); defer { lock.unlock() }; return _connectError }
        set { lock.lock(); _connectError = newValue; lock.unlock() }
    }

    public var autoPumpWrites: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _autoPumpWrites }
        set { lock.lock(); _autoPumpWrites = newValue; lock.unlock() }
    }

    // MARK: - Recorded Trace Logs
    private var _lifecycleEvents: [String] = []
    private var _transmittedChunks: [BLEWriteChunk] = []
    private var _sentWriteRequests: [(characteristicUUID: String?, data: Data, auditFrame: Data?)] = []
    private var _readRequests: [String] = []
    private var _notifyRequests: [(characteristicUUID: String, enabled: Bool)] = []
    private var _connectCount: Int = 0
    private var _disconnectCount: Int = 0

    public var lifecycleEvents: [String] {
        lock.lock(); defer { lock.unlock() }; return _lifecycleEvents
    }

    public var transmittedChunks: [BLEWriteChunk] {
        lock.lock(); defer { lock.unlock() }; return _transmittedChunks
    }

    public var sentWriteRequests: [(characteristicUUID: String?, data: Data, auditFrame: Data?)] {
        lock.lock(); defer { lock.unlock() }; return _sentWriteRequests
    }

    public var readRequests: [String] {
        lock.lock(); defer { lock.unlock() }; return _readRequests
    }

    public var notifyRequests: [(characteristicUUID: String, enabled: Bool)] {
        lock.lock(); defer { lock.unlock() }; return _notifyRequests
    }

    public var connectCount: Int {
        lock.lock(); defer { lock.unlock() }; return _connectCount
    }

    public var disconnectCount: Int {
        lock.lock(); defer { lock.unlock() }; return _disconnectCount
    }

    public init(
        slotID: BLESlotID,
        profile: BLELinkProfile,
        permission: BLELinkPermission,
        guardPolicy: any CommandGuardPolicy,
        broker: MockBLERadioBroker
    ) {
        self.slotID = slotID
        self.profile = profile
        self.permission = permission
        self.guardPolicy = guardPolicy
        self.broker = broker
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

    public var activeAttemptToken: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return _attemptToken
    }

    public var onStateChanged: (@Sendable (BLELinkSessionState) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onStateChanged }
        set { lock.lock(); _onStateChanged = newValue; lock.unlock() }
    }

    public var onCharacteristicsDiscovered: (@Sendable ([String: [String]]) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onCharacteristicsDiscovered }
        set { lock.lock(); _onCharacteristicsDiscovered = newValue; lock.unlock() }
    }

    public var onValueReceived: (@Sendable (_ characteristicUUID: String, _ data: Data) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onValueReceived }
        set { lock.lock(); _onValueReceived = newValue; lock.unlock() }
    }

    public var onWriteFailure: (@Sendable (_ characteristicUUID: String, _ errorMessage: String) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onWriteFailure }
        set { lock.lock(); _onWriteFailure = newValue; lock.unlock() }
    }

    public var onLog: (@Sendable (String) -> Void)? {
        get { lock.lock(); defer { lock.unlock() }; return _onLog }
        set { lock.lock(); _onLog = newValue; lock.unlock() }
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
        recordConnectMode(mode)

        if Task.isCancelled {
            throw BLERadioError.cancelled
        }

        guard let broker else {
            throw BLERadioError.bluetoothUnavailable("Mock broker unavailable")
        }

        guard broker.bluetoothAvailable else {
            let reason = broker.bluetoothStateDescription
            updateState(.bluetoothUnavailable(reason))
            throw BLERadioError.bluetoothUnavailable(reason)
        }

        guard !isInvalidated, broker.isCurrentSession(self, for: slotID) else {
            throw BLERadioError.cancelled
        }

        guard let peripheral = broker.cachedPeripheral(id: peripheralID) else {
            let err = BLERadioError.peripheralNotFound(peripheralID)
            updateState(.failed(reason: err.localizedDescription))
            throw err
        }

        let check = DeviceLeaseTable.isPeripheral(peripheral, eligibleFor: slotID, profile: profile)
        if !check.eligible {
            let reason = check.exclusionReason ?? "Excluded peripheral"
            updateState(.failed(reason: reason))
            throw BLERadioError.excludedPeripheral(reason: reason)
        }

        cleanupPriorMockAttemptForTargetSwitch(newPeripheralID: peripheralID, broker: broker)

        guard broker.acquireLease(peripheralID: peripheralID, for: slotID, sessionID: sessionID) else {
            if isInvalidated || !broker.isCurrentSession(self, for: slotID) {
                throw BLERadioError.cancelled
            }
            let holder = broker.leaseHolder(for: peripheralID)
            let err = BLERadioError.leaseDenied(peripheralID: peripheralID, heldBy: holder)
            updateState(.failed(reason: err.localizedDescription))
            throw err
        }

        guard let (token, injectedError) = beginMockAttempt(peripheralID: peripheralID) else {
            broker.releaseLease(peripheralID: peripheralID, for: slotID, sessionID: sessionID)
            throw BLERadioError.cancelled
        }

        if case .awaitPowerOn = mode {
            updateStateIfMatching(
                token: token,
                newState: .awaitingPowerOn(peripheralName: peripheral.name, peripheralID: peripheralID)
            )
        }
        updateStateIfMatching(
            token: token,
            newState: .connecting(peripheralName: peripheral.name, peripheralID: peripheralID)
        )

        if let injectedError {
            failMockAttemptIfMatching(
                token: token,
                peripheralID: peripheralID,
                state: .failed(reason: injectedError.localizedDescription),
                broker: broker
            )
            throw injectedError
        }

        let discoveredServices = broker.simulatedServices(for: peripheralID) ?? peripheral.advertisedServiceUUIDs
        if let rejectionReason = DeviceLeaseTable.validateDiscoveredServices(
            discoveredServices,
            for: slotID,
            profile: profile
        ) {
            failMockAttemptIfMatching(
                token: token,
                peripheralID: peripheralID,
                state: .failed(reason: rejectionReason),
                broker: broker
            )
            throw BLERadioError.excludedPeripheral(reason: rejectionReason)
        }

        let (configuredChars, supportsBoth) = broker.simulatedCharacteristics(for: peripheralID)
        let effectiveCharacteristics: [String: [String]]
        if configuredChars.isEmpty {
            effectiveCharacteristics = buildDefaultCharacteristics()
        } else {
            effectiveCharacteristics = configuredChars
        }

        guard applyMockGATTDiscovery(
            token: token,
            effectiveCharacteristics: effectiveCharacteristics,
            supportsBoth: supportsBoth
        ) else {
            cancelMockAttemptIfMatching(token: token)
            throw BLERadioError.cancelled
        }

        if Task.isCancelled {
            cancelMockAttemptIfMatching(token: token)
            throw BLERadioError.cancelled
        }

        if profile.gattSettleDelaySeconds > 0 {
            let nanos = UInt64(profile.gattSettleDelaySeconds * 1_000_000_000)
            do {
                try await Task.sleep(nanoseconds: nanos)
            } catch {
                cancelMockAttemptIfMatching(token: token)
                throw BLERadioError.cancelled
            }
        }

        if Task.isCancelled {
            cancelMockAttemptIfMatching(token: token)
            throw BLERadioError.cancelled
        }

        guard finalizeMockConnect(token: token, peripheralID: peripheralID, peripheralName: peripheral.name) else {
            cancelMockAttemptIfMatching(token: token)
            broker.releaseLease(peripheralID: peripheralID, for: slotID, sessionID: sessionID)
            throw BLERadioError.cancelled
        }

        emitCharacteristicsDiscovered(effectiveCharacteristics)
    }

    private func cleanupPriorMockAttemptForTargetSwitch(newPeripheralID: UUID, broker: MockBLERadioBroker) {
        lock.lock()
        let previousID = _connectingPeripheralID ?? _connectedPeripheralID
        guard let previousID, previousID != newPeripheralID else {
            lock.unlock()
            return
        }
        _attemptToken &+= 1
        _connectingPeripheralID = nil
        _connectedPeripheralID = nil
        _connectedPeripheralName = nil
        _discoveredCharacteristics = [:]
        writeQueue.clear()
        writeMonitorsByChar.removeAll()
        lock.unlock()

        broker.releaseLease(peripheralID: previousID, for: slotID, sessionID: sessionID)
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

    private func beginMockAttempt(peripheralID: UUID) -> (UInt64, Error?)? {
        lock.lock()
        defer { lock.unlock() }
        guard !_invalidated else {
            return nil
        }
        _attemptToken &+= 1
        let token = _attemptToken
        _connectCount += 1
        _connectingPeripheralID = peripheralID
        _connectedPeripheralID = nil
        _connectedPeripheralName = nil
        _discoveredCharacteristics = [:]
        writeQueue.clear()
        writeMonitorsByChar.removeAll()
        return (token, _connectError)
    }

    private func failMockAttemptIfMatching(
        token: UInt64,
        peripheralID: UUID,
        state nextState: BLELinkSessionState,
        broker: MockBLERadioBroker
    ) {
        lock.lock()
        guard _attemptToken == token else {
            lock.unlock()
            return
        }
        _attemptToken &+= 1
        _connectingPeripheralID = nil
        _connectedPeripheralID = nil
        _connectedPeripheralName = nil
        _discoveredCharacteristics = [:]
        writeQueue.clear()
        writeMonitorsByChar.removeAll()
        lock.unlock()

        broker.releaseLease(peripheralID: peripheralID, for: slotID, sessionID: sessionID)
        updateState(nextState)
    }

    private func cancelMockAttemptIfMatching(token: UInt64) {
        lock.lock()
        guard _attemptToken == token else {
            lock.unlock()
            return
        }
        _attemptToken &+= 1
        let previousID = _connectingPeripheralID ?? _connectedPeripheralID
        _connectingPeripheralID = nil
        _connectedPeripheralID = nil
        _connectedPeripheralName = nil
        _discoveredCharacteristics = [:]
        writeQueue.clear()
        writeMonitorsByChar.removeAll()
        let resetToIdle: Bool
        if case .bluetoothUnavailable = _state {
            resetToIdle = false
        } else {
            resetToIdle = true
        }
        lock.unlock()

        if let previousID {
            broker?.releaseLease(peripheralID: previousID, for: slotID, sessionID: sessionID)
        }
        if resetToIdle {
            updateState(.idle)
        }
    }

    private func applyMockGATTDiscovery(
        token: UInt64,
        effectiveCharacteristics: [String: [String]],
        supportsBoth: Bool
    ) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !_invalidated, _attemptToken == token else {
            return false
        }
        _discoveredCharacteristics = effectiveCharacteristics
        for uuid in effectiveCharacteristics.values.flatMap({ $0 }) {
            let norm = BLERadioUUID.normalize(uuid)
            writeMonitorsByChar[norm] = SilentWriteModeMonitor(
                initialMode: .withoutResponse,
                supportsWithoutResponse: true,
                supportsWithResponse: supportsBoth,
                timeoutSeconds: profile.silentWriteFlipTimeoutSeconds
            )
        }

        for readUUID in profile.readCharacteristicUUIDs {
            let norm = BLERadioUUID.normalize(readUUID)
            _readRequests.append(norm)
            _lifecycleEvents.append("read:\(norm)")
        }

        if let preAuth = profile.preSubscribeAuthWrite {
            let authChar = BLERadioUUID.normalize(preAuth.characteristicUUID)
            let normalizedPayload = preAuth.payload.startIndex == 0 ? preAuth.payload : Data(preAuth.payload)
            _lifecycleEvents.append("preSubscribeWrite:\(authChar)")
            _sentWriteRequests.append((characteristicUUID: authChar, data: normalizedPayload, auditFrame: normalizedPayload))
        }

        for notifyUUID in profile.notifyCharacteristicUUIDs {
            let norm = BLERadioUUID.normalize(notifyUUID)
            _notifyRequests.append((characteristicUUID: norm, enabled: true))
            _lifecycleEvents.append("setNotify:\(norm):true")
        }

        if profile.gattSettleDelaySeconds > 0 {
            _lifecycleEvents.append("settleDelay:\(profile.gattSettleDelaySeconds)")
        }
        return true
    }

    private func finalizeMockConnect(token: UInt64, peripheralID: UUID, peripheralName: String) -> Bool {
        let connectedState = BLELinkSessionState.connected(peripheralName: peripheralName, peripheralID: peripheralID)
        lock.lock()
        guard !_invalidated, _attemptToken == token else {
            lock.unlock()
            return false
        }
        _connectingPeripheralID = nil
        _connectedPeripheralID = peripheralID
        _connectedPeripheralName = peripheralName
        _lifecycleEvents.append("connected")
        let stateChanged = (_state != connectedState)
        if stateChanged {
            _state = connectedState
        }
        let callback = stateChanged ? _onStateChanged : nil
        let continuations = stateChanged ? Array(stateContinuations.values) : []
        lock.unlock()

        if stateChanged {
            stateSubject.send(connectedState)
            callback?(connectedState)
            for continuation in continuations {
                continuation.yield(connectedState)
            }
        }
        return true
    }

    public func disconnect() {
        lock.lock()
        _attemptToken &+= 1
        _disconnectCount += 1
        let previousID = _connectingPeripheralID ?? _connectedPeripheralID
        _connectingPeripheralID = nil
        _connectedPeripheralID = nil
        _connectedPeripheralName = nil
        _discoveredCharacteristics = [:]
        writeQueue.clear()
        writeMonitorsByChar.removeAll()
        let resetToIdle: Bool
        if case .bluetoothUnavailable = _state {
            resetToIdle = false
        } else {
            resetToIdle = true
        }
        lock.unlock()

        if let previousID {
            broker?.releaseLease(peripheralID: previousID, for: slotID, sessionID: sessionID)
        }
        if resetToIdle {
            updateState(.idle)
        }
    }

    public func write(_ data: Data, auditFrame: Data?, to characteristicUUID: String?) throws {
        let normalizedData = data.startIndex == 0 ? data : Data(data)
        let normalizedAuditFrame = auditFrame.map { $0.startIndex == 0 ? $0 : Data($0) }
        let validation = guardPolicy.validateOutbound(normalizedAuditFrame ?? normalizedData, permission: permission)
        if case .rejected(let reason) = validation {
            let label = characteristicUUID ?? profile.writeCharacteristicUUIDs.first ?? "unknown"
            emitWriteFailure(characteristicUUID: label, message: reason)
            emitLog("Mock write rejected by policy (\(guardPolicy.policyID)): \(reason)")
            throw BLERadioError.commandRejected(reason: reason)
        }

        lock.lock()
        let connected = _state.isConnected
        let discoveredMap = _discoveredCharacteristics
        lock.unlock()

        guard connected else {
            let label = characteristicUUID ?? profile.writeCharacteristicUUIDs.first ?? "unknown"
            emitWriteFailure(characteristicUUID: label, message: "Session is not connected")
            throw BLERadioError.notConnected
        }

        let targetUUID = resolveWriteCharacteristicUUID(explicit: characteristicUUID, discoveredMap: discoveredMap)
        guard let targetUUID else {
            let label = characteristicUUID ?? profile.writeCharacteristicUUIDs.first ?? "unspecified"
            emitWriteFailure(characteristicUUID: label, message: "Characteristic \(label) not found")
            throw BLERadioError.characteristicNotFound(label)
        }

        let norm = BLERadioUUID.normalize(targetUUID)
        lock.lock()
        _sentWriteRequests.append((characteristicUUID: norm, data: normalizedData, auditFrame: normalizedAuditFrame))
        let mode = writeMonitorsByChar[norm]?.currentMode ?? .withoutResponse
        writeQueue.enqueue(
            data: normalizedData,
            characteristicUUID: norm,
            preferredMode: mode,
            negotiatedMaxWriteLength: _maxWriteLength
        )
        let shouldAutoPump = _autoPumpWrites
        lock.unlock()

        if shouldAutoPump {
            pumpWrites()
        }
    }

    public func readValue(characteristicUUID: String) {
        let norm = BLERadioUUID.normalize(characteristicUUID)
        lock.lock()
        _readRequests.append(norm)
        lock.unlock()
    }

    public func setNotifyEnabled(_ enabled: Bool, characteristicUUID: String) {
        let norm = BLERadioUUID.normalize(characteristicUUID)
        lock.lock()
        _notifyRequests.append((characteristicUUID: norm, enabled: enabled))
        _lifecycleEvents.append("setNotify:\(norm):\(enabled)")
        lock.unlock()
    }

    // MARK: - Simulation & Inspection Hooks

    public func currentWriteMode(for characteristicUUID: String) -> BLEWriteMode? {
        let norm = BLERadioUUID.normalize(characteristicUUID)
        lock.lock()
        defer { lock.unlock() }
        return writeMonitorsByChar[norm]?.currentMode
    }

    public func queuedPacketCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return writeQueue.count
    }

    public func pumpWrites(at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.lock()
        var popped: [BLEWriteChunk] = []
        while let headChar = writeQueue.packets.first?.characteristicUUID {
            let modeOverride = writeMonitorsByChar[headChar]?.currentMode
            guard let chunk = writeQueue.nextChunk(
                canSendWriteWithoutResponse: _canSendWriteWithoutResponse,
                modeOverride: modeOverride
            ) else {
                break
            }
            writeMonitorsByChar[chunk.characteristicUUID]?.recordWriteSent(at: uptime)
            _transmittedChunks.append(chunk)
            popped.append(chunk)
            if chunk.mode == .withResponse {
                break
            }
        }
        lock.unlock()
        _ = popped
    }

    public func completeWriteWithResponse() {
        lock.lock()
        writeQueue.didCompleteWriteWithResponse()
        lock.unlock()
        pumpWrites()
    }

    /// Simulates an inbound GATT notification; drops callbacks carrying a stale `attemptToken`.
    @discardableResult
    public func simulateIncomingValue(
        characteristicUUID: String,
        data: Data,
        at uptime: TimeInterval = ProcessInfo.processInfo.systemUptime,
        attemptToken: UInt64? = nil
    ) -> Bool {
        let norm = BLERadioUUID.normalize(characteristicUUID)
        let normalizedData = data.startIndex == 0 ? data : Data(data)
        lock.lock()
        if let attemptToken, attemptToken != _attemptToken {
            lock.unlock()
            return false
        }
        guard _state.isConnected else {
            lock.unlock()
            return false
        }
        for key in writeMonitorsByChar.keys {
            writeMonitorsByChar[key]?.recordInboundResponse(at: uptime)
        }
        let callback = _onValueReceived
        lock.unlock()

        callback?(norm, normalizedData)
        return true
    }

    /// Evaluates silent-write timeout; drops checks carrying a stale `attemptToken`.
    @discardableResult
    public func evaluateSilentWriteTimeout(
        for characteristicUUID: String,
        at uptime: TimeInterval,
        attemptToken: UInt64? = nil
    ) -> BLEWriteMode? {
        let norm = BLERadioUUID.normalize(characteristicUUID)
        lock.lock()
        if let attemptToken, attemptToken != _attemptToken {
            lock.unlock()
            return nil
        }
        let flipped = writeMonitorsByChar[norm]?.evaluateTimeout(at: uptime)
        lock.unlock()

        if let flipped {
            emitLog("Silent write timeout on \(norm); flipped mode to \(flipped.rawValue)")
        }
        return flipped
    }

    /// Simulates an unexpected disconnect; drops stale `attemptToken` callbacks cleanly.
    @discardableResult
    public func simulateUnexpectedDisconnect(reason: String, attemptToken: UInt64? = nil) -> Bool {
        lock.lock()
        if let attemptToken, attemptToken != _attemptToken {
            lock.unlock()
            return false
        }
        _attemptToken &+= 1
        let previousID = _connectingPeripheralID ?? _connectedPeripheralID
        _connectingPeripheralID = nil
        _connectedPeripheralID = nil
        _connectedPeripheralName = nil
        _discoveredCharacteristics = [:]
        writeQueue.clear()
        lock.unlock()

        if let previousID {
            broker?.releaseLease(peripheralID: previousID, for: slotID, sessionID: sessionID)
        }
        updateState(.reconnecting(reason: reason))
        return true
    }

    internal func handleBluetoothUnavailable(description: String) {
        lock.lock()
        _attemptToken &+= 1
        let previousID = _connectingPeripheralID ?? _connectedPeripheralID
        _connectingPeripheralID = nil
        _connectedPeripheralID = nil
        _connectedPeripheralName = nil
        _discoveredCharacteristics = [:]
        writeQueue.clear()
        lock.unlock()

        if let previousID {
            broker?.releaseLease(peripheralID: previousID, for: slotID, sessionID: sessionID)
        }
        updateState(.bluetoothUnavailable(description))
    }

    // MARK: - Helpers

    private func buildDefaultCharacteristics() -> [String: [String]] {
        var result: [String: [String]] = [:]
        let primaryService = profile.serviceUUIDs.first.map(BLERadioUUID.normalize) ?? "FFF0"
        var primaryChars: [String] = []
        primaryChars.append(contentsOf: profile.notifyCharacteristicUUIDs.map(BLERadioUUID.normalize))
        primaryChars.append(contentsOf: profile.writeCharacteristicUUIDs.map(BLERadioUUID.normalize))
        primaryChars.append(contentsOf: profile.readCharacteristicUUIDs.map(BLERadioUUID.normalize))
        if let preAuth = profile.preSubscribeAuthWrite {
            let authService = BLERadioUUID.normalize(preAuth.serviceUUID)
            let authChar = BLERadioUUID.normalize(preAuth.characteristicUUID)
            if authService == primaryService {
                primaryChars.append(authChar)
            } else {
                result[authService] = [authChar]
            }
        }
        if !primaryChars.isEmpty {
            result[primaryService] = Array(Set(primaryChars)).sorted()
        }
        return result
    }

    private func resolveWriteCharacteristicUUID(
        explicit: String?,
        discoveredMap: [String: [String]]
    ) -> String? {
        let allDiscovered = discoveredMap.values.flatMap { $0 }
        if let explicit {
            return allDiscovered.first(where: { BLERadioUUID.matches($0, explicit) })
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

    private func updateStateIfMatching(token: UInt64, newState: BLELinkSessionState) {
        lock.lock()
        guard _attemptToken == token, _state != newState else {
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

    private func emitCharacteristicsDiscovered(_ map: [String: [String]]) {
        lock.lock()
        let callback = _onCharacteristicsDiscovered
        lock.unlock()
        callback?(map)
    }

    private func emitWriteFailure(characteristicUUID: String, message: String) {
        lock.lock()
        let callback = _onWriteFailure
        lock.unlock()
        callback?(characteristicUUID, message)
    }

    private func emitLog(_ message: String) {
        lock.lock()
        let callback = _onLog
        lock.unlock()
        callback?(message)
    }
}
