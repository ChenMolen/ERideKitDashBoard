import Combine
import CoreBluetooth
import ERideDomain
import Foundation

/// Sole `CBCentralManager` owner managing unified multi-slot scans, exclusive leases, and session routing.
public final class BLERadioBroker: NSObject, BLERadioBrokerProtocol, CBCentralManagerDelegate, @unchecked Sendable {
    private let bleQueue = DispatchQueue(label: "com.eridekit.radio.ble", qos: .userInitiated)
    private let lock = NSLock()
    private let leaseTable = DeviceLeaseTable()
    private let logger: (any RideLoggerProtocol)?

    private var central: CBCentralManager?
    private var scanScheduler = BLEScanScheduler()
    private var scanPlanTracker = BLEScanPlanTracker()
    private var discoveryCoalescer = BLEDiscoveryCoalescer(minDuplicateInterval: 0.20)
    private var pendingDiscoveryFlushWorkItem: DispatchWorkItem?

    private var _bluetoothAvailable: Bool = false
    private var _bluetoothStateDescription: String = "Initializing"
    private var _discoveredByID: [UUID: BLEDiscoveredPeripheral] = [:]
    private var _cbPeripheralsByID: [UUID: CBPeripheral] = [:]
    private var _sessionsBySlot: [BLESlotID: BLELinkSession] = [:]
    private var _leaseOwnersByPeripheral: [UUID: UUID] = [:]
    private var _activeConnectionSessionByPeripheral: [UUID: UUID] = [:]

    private var _onDiscoveredPeripheralsChanged: (@Sendable ([BLEDiscoveredPeripheral]) -> Void)?
    private var _onBluetoothStateChanged: (@Sendable (_ available: Bool, _ description: String) -> Void)?

    private let discoveredSubject = CurrentValueSubject<[BLEDiscoveredPeripheral], Never>([])
    private let bluetoothStateSubject = CurrentValueSubject<(available: Bool, description: String), Never>((false, "Initializing"))
    private var discoveredContinuations: [UUID: AsyncStream<[BLEDiscoveredPeripheral]>.Continuation] = [:]

    public init(
        restoreIdentifier: String? = nil,
        logger: (any RideLoggerProtocol)? = nil
    ) {
        self.logger = logger
        super.init()
        let options = Self.makeCentralOptions(restoreIdentifier: restoreIdentifier)
        self.central = CBCentralManager(delegate: self, queue: bleQueue, options: options)
    }

    deinit {
        pendingDiscoveryFlushWorkItem?.cancel()
    }

    // MARK: - Central Options

    internal static func makeCentralOptions(restoreIdentifier: String?) -> [String: Any] {
        #if os(iOS)
        var options: [String: Any] = [
            CBCentralManagerOptionShowPowerAlertKey: true
        ]
        if let restoreIdentifier,
           let backgroundModes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String],
           backgroundModes.contains("bluetooth-central") {
            options[CBCentralManagerOptionRestoreIdentifierKey] = restoreIdentifier
        }
        return options
        #else
        _ = restoreIdentifier
        return [:]
        #endif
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
        scanScheduler.registerScan(for: slot, profile: profile, allowDuplicates: allowDuplicates)
        lock.unlock()

        bleQueue.async { [weak self] in
            self?.applyCurrentScanPlanOnQueue()
        }
    }

    public func stopScan(for slot: BLESlotID) {
        lock.lock()
        scanScheduler.unregisterScan(for: slot)
        lock.unlock()

        bleQueue.async { [weak self] in
            self?.applyCurrentScanPlanOnQueue()
        }
    }

    public func retrieveSystemConnectedPeripherals(serviceUUIDs: [String]) -> [BLEDiscoveredPeripheral] {
        guard bluetoothAvailable else {
            return []
        }

        let cbuuids = serviceUUIDs.compactMap(BLERadioUUID.parseCBUUID)
        guard !cbuuids.isEmpty, let central else {
            return []
        }

        let connected = central.retrieveConnectedPeripherals(withServices: cbuuids)
        let now = Date()
        let mapped: [BLEDiscoveredPeripheral] = connected.map { peripheral in
            BLEDiscoveredPeripheral(
                id: peripheral.identifier,
                name: peripheral.name ?? peripheral.identifier.uuidString,
                rssi: 0,
                advertisedServiceUUIDs: serviceUUIDs.map(BLERadioUUID.normalize),
                manufacturerData: nil,
                localName: peripheral.name,
                isSystemConnected: true,
                lastSeen: now
            )
        }

        var insertedAny = false
        lock.lock()
        for peripheral in connected {
            _cbPeripheralsByID[peripheral.identifier] = peripheral
        }
        for item in mapped where _discoveredByID[item.id] == nil {
            _discoveredByID[item.id] = item
            insertedAny = true
        }
        let snapshot = insertedAny ? Self.sortedPeripherals(_discoveredByID.values) : nil
        let callback = insertedAny ? _onDiscoveredPeripheralsChanged : nil
        let continuations = insertedAny ? Array(discoveredContinuations.values) : []
        lock.unlock()

        if let snapshot {
            discoveredSubject.send(snapshot)
            callback?(snapshot)
            for continuation in continuations {
                continuation.yield(snapshot)
            }
        }

        return mapped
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

    public func leaseHolder(for peripheralID: UUID) -> BLESlotID? {
        leaseTable.leaseHolder(for: peripheralID)
    }

    public func openSession(
        slot: BLESlotID,
        profile: BLELinkProfile,
        permission: BLELinkPermission,
        guardPolicy: any CommandGuardPolicy
    ) throws -> any BLELinkSessionProtocol {
        let session = BLELinkSession(
            slotID: slot,
            profile: profile,
            permission: permission,
            guardPolicy: guardPolicy,
            broker: self,
            bleQueue: bleQueue,
            logger: logger
        )

        let previousSession: BLELinkSession?
        lock.lock()
        previousSession = _sessionsBySlot[slot]
        _sessionsBySlot[slot] = session
        lock.unlock()

        previousSession?.markInvalidated()
        previousSession?.disconnect()
        return session
    }

    public func invalidateSession(_ session: any BLELinkSessionProtocol, for slot: BLESlotID) {
        lock.lock()
        if let existing = _sessionsBySlot[slot], existing === session {
            _sessionsBySlot.removeValue(forKey: slot)
        }
        lock.unlock()
        (session as? BLELinkSession)?.markInvalidated()
        session.disconnect()
    }

    /// Returns discovered peripherals filtered for a specific slot's profile and active lease exclusions.
    public func discoveredPeripherals(
        for slot: BLESlotID,
        profile: BLELinkProfile
    ) -> [BLEDiscoveredPeripheral] {
        lock.lock()
        let all = Self.sortedPeripherals(_discoveredByID.values)
        let scheduler = scanScheduler
        lock.unlock()
        return scheduler.filteredPeripherals(from: all, for: slot, profile: profile, leaseTable: leaseTable)
    }

    // MARK: - Internal Session Support

    internal func acquireLease(peripheralID: UUID, for slot: BLESlotID, sessionID: UUID) -> Bool {
        guard isEligibleForLease(peripheralID: peripheralID, slot: slot) else {
            return false
        }
        lock.lock()
        guard let currentSession = _sessionsBySlot[slot], currentSession.sessionID == sessionID else {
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

    internal func isCurrentSession(_ session: BLELinkSession, for slot: BLESlotID) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return _sessionsBySlot[slot]?.sessionID == session.sessionID
    }

    internal func enqueueBarrierForTesting(_ block: @escaping @Sendable () -> Void) {
        bleQueue.async(execute: block)
    }

    private func isEligibleForLease(peripheralID: UUID, slot: BLESlotID) -> Bool {
        if let discovered = cachedDiscoveredPeripheral(id: peripheralID) {
            if let rejection = DeviceLeaseTable.validateDiscoveredServices(
                discovered.advertisedServiceUUIDs,
                for: slot,
                profile: BLELinkProfile(slotID: slot, pluginID: "lease.check", serviceUUIDs: [])
            ) {
                logger?.log("Lease denied for \(peripheralID.uuidString): \(rejection)", category: "BLE.Broker")
                return false
            }
        }
        return true
    }

    internal func cachedDiscoveredPeripheral(id: UUID) -> BLEDiscoveredPeripheral? {
        lock.lock()
        defer { lock.unlock() }
        return _discoveredByID[id]
    }

    internal func resolveCBPeripheral(for id: UUID) -> CBPeripheral? {
        lock.lock()
        let cached = _cbPeripheralsByID[id]
        lock.unlock()
        if let cached {
            return cached
        }
        guard let central else { return nil }
        let retrieved = central.retrievePeripherals(withIdentifiers: [id])
        if let found = retrieved.first {
            lock.lock()
            _cbPeripheralsByID[id] = found
            lock.unlock()
            return found
        }
        return nil
    }

    internal func requestConnectOnQueue(peripheralID: UUID, sessionID: UUID) {
        lock.lock()
        if let owner = _leaseOwnersByPeripheral[peripheralID], owner != sessionID {
            lock.unlock()
            return
        }
        _activeConnectionSessionByPeripheral[peripheralID] = sessionID
        lock.unlock()

        guard let peripheral = resolveCBPeripheral(for: peripheralID) else {
            return
        }
        central?.connect(peripheral, options: nil)
    }

    internal func requestDisconnectOnQueue(peripheralID: UUID, sessionID: UUID) {
        lock.lock()
        let activeOwner = _activeConnectionSessionByPeripheral[peripheralID]
        let leaseOwner = _leaseOwnersByPeripheral[peripheralID]
        if let activeOwner, activeOwner != sessionID {
            lock.unlock()
            return
        }
        if activeOwner == nil, let leaseOwner, leaseOwner != sessionID {
            lock.unlock()
            return
        }
        if activeOwner == sessionID {
            _activeConnectionSessionByPeripheral.removeValue(forKey: peripheralID)
        }
        let peripheral = _cbPeripheralsByID[peripheralID]
        lock.unlock()

        if let peripheral {
            central?.cancelPeripheralConnection(peripheral)
        }
    }

    // MARK: - CBCentralManagerDelegate (runs on bleQueue)

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let (available, description) = Self.describeState(central.state)

        lock.lock()
        _bluetoothAvailable = available
        _bluetoothStateDescription = description
        let callback = _onBluetoothStateChanged
        let sessions = Array(_sessionsBySlot.values)
        lock.unlock()

        bluetoothStateSubject.send((available, description))
        callback?(available, description)

        if available {
            applyCurrentScanPlanOnQueue()
        } else {
            scanPlanTracker.reset()
            pendingDiscoveryFlushWorkItem?.cancel()
            pendingDiscoveryFlushWorkItem = nil
            discoveryCoalescer.reset()
            for session in sessions {
                session.handleBluetoothUnavailableOnQueue(description)
            }
        }
    }

    #if os(iOS)
    public func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard let restoredPeripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] else {
            return
        }
        lock.lock()
        for peripheral in restoredPeripherals {
            _cbPeripheralsByID[peripheral.identifier] = peripheral
        }
        lock.unlock()
        logger?.log("Restored \(restoredPeripherals.count) peripheral handle(s)", category: "BLE.Broker")
    }
    #endif

    public func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let localName = advertisementData[CBAdvertisementDataLocalNameKey] as? String
        let resolvedName = localName ?? peripheral.name ?? peripheral.identifier.uuidString
        let advertisedUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?
            .map { BLERadioUUID.normalize($0.uuidString) } ?? []
        let manufacturerData = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data

        let entry = BLEDiscoveredPeripheral(
            id: peripheral.identifier,
            name: resolvedName,
            rssi: RSSI.intValue,
            advertisedServiceUUIDs: advertisedUUIDs,
            manufacturerData: manufacturerData,
            localName: localName,
            isSystemConnected: false,
            lastSeen: Date()
        )

        lock.lock()
        let previous = _discoveredByID[peripheral.identifier]
        _cbPeripheralsByID[peripheral.identifier] = peripheral
        _discoveredByID[peripheral.identifier] = entry
        lock.unlock()

        let nowUptime = ProcessInfo.processInfo.systemUptime
        switch discoveryCoalescer.recordDiscovery(previous: previous, current: entry, nowUptime: nowUptime) {
        case .emitNow:
            pendingDiscoveryFlushWorkItem?.cancel()
            pendingDiscoveryFlushWorkItem = nil
            emitDiscoveredSnapshotOnQueue()
        case .scheduleFlush(let delay):
            let work = DispatchWorkItem { [weak self] in
                self?.flushPendingDiscoveriesOnQueue()
            }
            pendingDiscoveryFlushWorkItem = work
            bleQueue.asyncAfter(deadline: .now() + delay, execute: work)
        case .alreadyScheduled:
            break
        }
    }

    private func flushPendingDiscoveriesOnQueue() {
        pendingDiscoveryFlushWorkItem = nil
        guard discoveryCoalescer.consumeScheduledFlush(nowUptime: ProcessInfo.processInfo.systemUptime) else {
            return
        }
        emitDiscoveredSnapshotOnQueue()
    }

    private func emitDiscoveredSnapshotOnQueue() {
        lock.lock()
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

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard let session = owningSessionOnQueue(for: peripheral.identifier) else {
            logger?.log(
                "Received unexpected didConnect for unleased peripheral \(peripheral.identifier.uuidString); cancelling",
                category: "BLE.Broker"
            )
            central.cancelPeripheralConnection(peripheral)
            return
        }
        session.handleCentralDidConnectOnQueue(peripheral)
    }

    public func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        guard let session = owningSessionOnQueue(for: peripheral.identifier) else {
            return
        }
        session.handleCentralDidFailToConnectOnQueue(peripheral, error: error)
    }

    public func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        guard let session = owningSessionOnQueue(for: peripheral.identifier) else {
            return
        }
        session.handleCentralDidDisconnectOnQueue(peripheral, error: error)
    }

    // MARK: - Private Helpers

    private func applyCurrentScanPlanOnQueue() {
        guard let central, central.state == .poweredOn else {
            scanPlanTracker.reset()
            return
        }

        lock.lock()
        let plan = scanScheduler.currentPlan()
        lock.unlock()

        switch scanPlanTracker.transition(to: plan) {
        case .noChange:
            return
        case .stopScan:
            central.stopScan()
        case .startScan(let serviceUUIDs, let allowDuplicates):
            let cbuuids = serviceUUIDs?.compactMap(BLERadioUUID.parseCBUUID)
            let servicesArg: [CBUUID]? = (cbuuids?.isEmpty == false) ? cbuuids : nil
            central.scanForPeripherals(
                withServices: servicesArg,
                options: [CBCentralManagerScanOptionAllowDuplicatesKey: allowDuplicates]
            )
        }
    }

    private func owningSessionOnQueue(for peripheralID: UUID) -> BLELinkSession? {
        if let holder = leaseTable.leaseHolder(for: peripheralID) {
            lock.lock()
            let session = _sessionsBySlot[holder]
            let leaseOwner = _leaseOwnersByPeripheral[peripheralID]
            lock.unlock()
            if let session,
               (leaseOwner == nil || session.sessionID == leaseOwner),
               session.matchesTargetOnQueue(peripheralID) {
                return session
            }
        }

        lock.lock()
        let leaseOwner = _leaseOwnersByPeripheral[peripheralID]
        let sessions = Array(_sessionsBySlot.values)
        lock.unlock()
        if let leaseOwner {
            return sessions.first(where: { $0.sessionID == leaseOwner && $0.matchesTargetOnQueue(peripheralID) })
        }
        return sessions.first(where: { $0.matchesTargetOnQueue(peripheralID) })
    }

    private static func sortedPeripherals<S: Sequence>(_ items: S) -> [BLEDiscoveredPeripheral] where S.Element == BLEDiscoveredPeripheral {
        items.sorted { lhs, rhs in
            if lhs.rssi != rhs.rssi {
                return lhs.rssi > rhs.rssi
            }
            return lhs.id.uuidString < rhs.id.uuidString
        }
    }

    private static func describeState(_ state: CBManagerState) -> (Bool, String) {
        switch state {
        case .poweredOn:
            return (true, "Bluetooth Powered On")
        case .poweredOff:
            return (false, "Bluetooth Powered Off")
        case .unauthorized:
            return (false, "Bluetooth Unauthorized")
        case .unsupported:
            return (false, "Bluetooth Unsupported")
        case .resetting:
            return (false, "Bluetooth Resetting")
        case .unknown:
            return (false, "Bluetooth Unknown")
        @unknown default:
            return (false, "Bluetooth Unavailable")
        }
    }
}
