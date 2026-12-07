import Foundation
import ERideDomain

/// Generic managed motor-controller BLE client operating purely over `BLERadioBrokerProtocol` and `MotorControllerDriver`.
public final class GenericControllerClient: @unchecked Sendable {
    public let driver: any MotorControllerDriver
    private let broker: any BLERadioBrokerProtocol
    private let logger: (any RideLoggerProtocol)?
    private let queue = DispatchQueue(label: "com.eridekit.core.controllerclient", qos: .userInitiated)
    private let lock = NSLock()
    private let bindBrokerDiscovery: Bool

    public let watchdogTimeoutSeconds: TimeInterval
    public let backoffBaseSeconds: TimeInterval
    public let maxBackoffSeconds: TimeInterval

    private var _state: BLELinkSessionState = .idle
    private var _boundPeripheralID: UUID?
    private var _connectedDeviceID: UUID?
    private var _frameRateHz: Double = 0
    private var _validFrames: Int = 0
    private var _discoveredPeripherals: [BLEDiscoveredPeripheral] = []

    private var _onStateChanged: (@Sendable (BLELinkSessionState) -> Void)?
    private var _onObservation: (@Sendable (TelemetryObservation) -> Void)?
    private var _onStatsChanged: (@Sendable (_ frameRateHz: Double, _ validFrames: Int) -> Void)?
    private var _onDevicesDiscovered: (@Sendable ([BLEDiscoveredPeripheral]) -> Void)?
    private var _onLog: (@Sendable (String) -> Void)?

    private var running = false
    private var manualScanOnly = false
    private var didBindBrokerDiscovery = false
    private var session: (any BLELinkSessionProtocol)?
    private var leasedPeripheralID: UUID?
    private var connectionEpoch: UInt64 = 0
    private var retryAttempt = 0
    private var lastRxUptime: TimeInterval = 0
    private var latestSpeedKmh: Double?
    private var latestPowerWatts: Double?
    private var frameUptimes: [TimeInterval] = []
    private var activePollIntervalMs: Int = 0
    private var pollTimer: DispatchSourceTimer?
    private var watchdogTimer: DispatchSourceTimer?
    private var reconnectWorkItem: DispatchWorkItem?
    private var connectTask: Task<Void, Never>?
    private var connectAttemptInFlight = false
    private var hasReceivedFrameInSession = false

    public var state: BLELinkSessionState { lock.withLock { _state } }
    public var connectedDeviceID: UUID? { lock.withLock { _connectedDeviceID } }
    public var frameRateHz: Double { lock.withLock { _frameRateHz } }
    public var validFrames: Int { lock.withLock { _validFrames } }
    public var discoveredPeripherals: [BLEDiscoveredPeripheral] { lock.withLock { _discoveredPeripherals } }

    public var boundPeripheralID: UUID? {
        get { lock.withLock { _boundPeripheralID } }
        set { lock.withLock { _boundPeripheralID = newValue } }
    }

    public var onStateChanged: (@Sendable (BLELinkSessionState) -> Void)? {
        get { lock.withLock { _onStateChanged } }
        set { lock.withLock { _onStateChanged = newValue } }
    }

    public var onObservation: (@Sendable (TelemetryObservation) -> Void)? {
        get { lock.withLock { _onObservation } }
        set { lock.withLock { _onObservation = newValue } }
    }

    public var onStatsChanged: (@Sendable (_ frameRateHz: Double, _ validFrames: Int) -> Void)? {
        get { lock.withLock { _onStatsChanged } }
        set { lock.withLock { _onStatsChanged = newValue } }
    }

    public var onDevicesDiscovered: (@Sendable ([BLEDiscoveredPeripheral]) -> Void)? {
        get { lock.withLock { _onDevicesDiscovered } }
        set { lock.withLock { _onDevicesDiscovered = newValue } }
    }

    public var onLog: (@Sendable (String) -> Void)? {
        get { lock.withLock { _onLog } }
        set { lock.withLock { _onLog = newValue } }
    }

    public init(
        driver: any MotorControllerDriver,
        broker: any BLERadioBrokerProtocol,
        logger: (any RideLoggerProtocol)? = nil,
        watchdogTimeoutSeconds: TimeInterval = 6.0,
        backoffBaseSeconds: TimeInterval = 1.2,
        maxBackoffSeconds: TimeInterval = 8.0,
        bindBrokerDiscovery: Bool = true
    ) {
        self.driver = driver
        self.broker = broker
        self.logger = logger
        self.watchdogTimeoutSeconds = max(0.2, watchdogTimeoutSeconds)
        self.backoffBaseSeconds = max(0.05, backoffBaseSeconds)
        self.maxBackoffSeconds = max(0.1, maxBackoffSeconds)
        self.bindBrokerDiscovery = bindBrokerDiscovery
    }

    deinit {
        if lock.withLock({ didBindBrokerDiscovery }) {
            BrokerDiscoveryMultiplexer.shared.unregister(broker: broker, ownerID: ObjectIdentifier(self))
        }
        connectTask?.cancel()
        pollTimer?.cancel()
        watchdogTimer?.cancel()
        reconnectWorkItem?.cancel()
        let activeSession = session
        let activeBroker = broker
        let leasedID = leasedPeripheralID
        queue.async {
            activeBroker.stopScan(for: .controller)
            if let activeSession {
                activeSession.onStateChanged = nil
                activeSession.onCharacteristicsDiscovered = nil
                activeSession.onValueReceived = nil
                activeSession.onWriteFailure = nil
                activeSession.onLog = nil
                activeBroker.invalidateSession(activeSession, for: .controller)
            }
            if let leasedID {
                activeBroker.releaseLease(peripheralID: leasedID, for: .controller)
            }
        }
    }

    public func configure(profile: VehicleProfile) {
        driver.configure(profile: profile)
    }

    public func start() {
        ensureBrokerDiscoveryHook()
        queue.async { [weak self] in
            guard let self else { return }
            self.manualScanOnly = false
            guard !self.running else { return }
            self.running = true
            self.retryAttempt = 0
            self.beginConnectOrScan()
        }
    }

    public func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.running = false
            self.manualScanOnly = false
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.teardownConnection()
            self.broker.stopScan(for: .controller)
            self.emitState(.idle)
            self.emitLog("\(self.driver.displayName) 已停止")
        }
    }

    public func startManualScan() {
        ensureBrokerDiscoveryHook()
        queue.async { [weak self] in
            guard let self else { return }
            self.manualScanOnly = true
            self.emitState(.scanning)
            self.broker.startScan(for: .controller, profile: self.driver.linkProfile, allowDuplicates: false)
            self.processDiscoveryList(self.broker.discoveredPeripherals)
        }
    }

    public func connect(deviceID: UUID) {
        ensureBrokerDiscoveryHook()
        queue.async { [weak self] in
            guard let self else { return }
            self.lock.withLock { self._boundPeripheralID = deviceID }
            self.manualScanOnly = false
            self.running = true
            self.retryAttempt = 0
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.teardownConnection()
            self.connectToPeripheral(
                id: deviceID,
                displayName: self.lookupDisplayName(for: deviceID),
                mode: .interactive()
            )
        }
    }

    public func nudgeReconnectIfNeeded() {
        queue.async { [weak self] in
            guard let self else { return }
            guard self.running, !self.manualScanOnly, self.session == nil, self.broker.bluetoothAvailable else {
                return
            }
            let currentState = self.lock.withLock { self._state }
            let shouldWake: Bool
            if self.reconnectWorkItem != nil {
                shouldWake = true
            } else {
                switch currentState {
                case .bluetoothUnavailable, .reconnecting, .failed, .idle:
                    shouldWake = true
                case .scanning, .awaitingPowerOn, .connecting, .connected:
                    shouldWake = false
                }
            }
            guard shouldWake else { return }
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.retryAttempt = 0
            self.beginConnectOrScan()
        }
    }

    public func ingestDiscoveredPeripherals(_ peripherals: [BLEDiscoveredPeripheral]) {
        queue.async { [weak self] in
            self?.processDiscoveryList(peripherals)
        }
    }

    // MARK: - Internal Lifecycle (Serial Queue Only)

    private func ensureBrokerDiscoveryHook() {
        guard bindBrokerDiscovery else { return }
        let shouldBind = lock.withLock { () -> Bool in
            if didBindBrokerDiscovery { return false }
            didBindBrokerDiscovery = true
            return true
        }
        guard shouldBind else { return }
        BrokerDiscoveryMultiplexer.shared.register(broker: broker, owner: self) { [weak self] peripherals in
            self?.ingestDiscoveredPeripherals(peripherals)
        }
    }

    private func beginConnectOrScan() {
        guard running else { return }
        guard broker.bluetoothAvailable else {
            emitState(.bluetoothUnavailable(broker.bluetoothStateDescription))
            return
        }

        let boundID = lock.withLock { _boundPeripheralID }
        if let boundID {
            connectToPeripheral(
                id: boundID,
                displayName: lookupDisplayName(for: boundID),
                mode: .awaitPowerOn()
            )
            return
        }

        // Check system-connected and already-discovered peripherals using strict confidence > 0 (never blind-connect)
        let systemConnected = broker.retrieveSystemConnectedPeripherals(serviceUUIDs: driver.linkProfile.serviceUUIDs)
        let combined = systemConnected + broker.discoveredPeripherals
        if let match = selectBestCandidate(from: combined, boundID: nil) {
            emitLog("匹配到\(driver.displayName)：\(match.name)")
            connectToPeripheral(id: match.id, displayName: match.name, mode: .interactive())
            return
        }

        emitState(.scanning)
        broker.startScan(for: .controller, profile: driver.linkProfile, allowDuplicates: false)
    }

    private func startScanFallbackForBoundPeripheral() {
        teardownConnection()
        guard running else { return }
        emitState(.scanning)
        emitLog("未在系统蓝牙缓存找到已绑定设备，已切回低功耗扫描等待通电")
        broker.startScan(for: .controller, profile: driver.linkProfile, allowDuplicates: false)
    }

    private func processDiscoveryList(_ peripherals: [BLEDiscoveredPeripheral]) {
        let shouldSeekCandidate = running && !manualScanOnly && session == nil
        let devCallback = lock.withLock { _onDevicesDiscovered }
        if devCallback == nil && !shouldSeekCandidate {
            return
        }

        let sorted = peripherals.sorted { $0.rssi > $1.rssi }
        lock.withLock {
            _discoveredPeripherals = sorted
        }
        devCallback?(sorted)

        guard shouldSeekCandidate else { return }
        let boundID = lock.withLock { _boundPeripheralID }
        if let candidate = selectBestCandidate(from: sorted, boundID: boundID) {
            reconnectWorkItem?.cancel()
            reconnectWorkItem = nil
            connectToPeripheral(id: candidate.id, displayName: candidate.name, mode: .interactive())
        }
    }

    private func selectBestCandidate(
        from peripherals: [BLEDiscoveredPeripheral],
        boundID: UUID?
    ) -> BLEDiscoveredPeripheral? {
        if let boundID {
            return peripherals.first { p in
                guard p.id == boundID else { return false }
                let holder = broker.leaseHolder(for: p.id)
                return holder == nil || holder == .controller
            }
        }

        var best: (peripheral: BLEDiscoveredPeripheral, score: Int)?
        for p in peripherals {
            if let holder = broker.leaseHolder(for: p.id), holder != .controller {
                continue
            }
            let score = driver.matchConfidence(for: p, boundPeripheralID: nil)
            guard score > 0 else { continue }
            if let currentBest = best {
                if score > currentBest.score || (score == currentBest.score && p.rssi > currentBest.peripheral.rssi) {
                    best = (p, score)
                }
            } else {
                best = (p, score)
            }
        }
        return best?.peripheral
    }

    private func lookupDisplayName(for id: UUID) -> String {
        let cached = lock.withLock { _discoveredPeripherals.first(where: { $0.id == id })?.name }
        if let cached, !cached.isEmpty { return cached }
        if let disc = broker.discoveredPeripherals.first(where: { $0.id == id }), !disc.name.isEmpty {
            return disc.name
        }
        return driver.displayName
    }

    private func connectToPeripheral(id: UUID, displayName: String, mode: BLELinkConnectMode) {
        guard running else { return }
        if let holder = broker.leaseHolder(for: id), holder != .controller {
            emitLog("外设 \(id.uuidString.prefix(8)) 已被 \(holder.displayName) 占用，拒绝连接")
            emitState(.failed(reason: "设备已被\(holder.displayName)占用"))
            return
        }
        guard broker.acquireLease(peripheralID: id, for: .controller) else {
            emitLog("获取控制器租约失败：\(id.uuidString.prefix(8))")
            scheduleReconnect(reason: "租约获取失败")
            return
        }

        broker.stopScan(for: .controller)
        leasedPeripheralID = id
        connectionEpoch &+= 1
        let epoch = connectionEpoch

        do {
            let newSession = try broker.openSession(
                slot: .controller,
                profile: driver.linkProfile,
                permission: .readOnlyTelemetry,
                guardPolicy: driver.commandGuard
            )
            session = newSession
            connectAttemptInFlight = true
            hasReceivedFrameInSession = false
            wireSessionCallbacks(newSession, peripheralID: id, epoch: epoch)
            switch mode {
            case .awaitPowerOn:
                emitState(.awaitingPowerOn(peripheralName: displayName, peripheralID: id))
                emitLog("等待 \(displayName) (\(id.uuidString.prefix(8))) 通电…")
            case .interactive:
                emitState(.connecting(peripheralName: displayName, peripheralID: id))
                emitLog("正在连接 \(displayName) (\(id.uuidString.prefix(8)))…")
            }

            connectTask?.cancel()
            connectTask = Task { [weak self] in
                guard !Task.isCancelled else { return }
                let canProceed: Bool = await withCheckedContinuation { cont in
                    guard let self else {
                        cont.resume(returning: false)
                        return
                    }
                    self.queue.async { [weak self] in
                        guard let self,
                              !Task.isCancelled,
                              self.running,
                              self.connectionEpoch == epoch,
                              self.session === newSession else {
                            cont.resume(returning: false)
                            return
                        }
                        cont.resume(returning: true)
                    }
                }
                guard canProceed, !Task.isCancelled else { return }
                do {
                    try await newSession.connect(peripheralID: id, mode: mode)
                    self?.queue.async { [weak self] in
                        guard let self, self.connectionEpoch == epoch, self.session === newSession else { return }
                        self.connectAttemptInFlight = false
                    }
                } catch {
                    self?.queue.async { [weak self] in
                        guard let self, self.running, self.connectionEpoch == epoch, self.session === newSession else {
                            newSession.disconnect()
                            return
                        }
                        self.connectAttemptInFlight = false
                        let kind = (error as? any BLELinkErrorClassifiable)?.bleLinkErrorKind
                        switch kind {
                        case .cancelled:
                            return
                        case .bluetoothUnavailable:
                            self.teardownConnection()
                            self.emitState(.bluetoothUnavailable(self.broker.bluetoothStateDescription))
                        case .peripheralNotFound:
                            if case .awaitPowerOn = mode {
                                self.startScanFallbackForBoundPeripheral()
                            } else {
                                self.handleSessionDrop(reason: error.localizedDescription)
                            }
                        default:
                            self.handleSessionDrop(reason: error.localizedDescription)
                        }
                    }
                }
            }
        } catch {
            broker.releaseLease(peripheralID: id, for: .controller)
            leasedPeripheralID = nil
            scheduleReconnect(reason: error.localizedDescription)
        }
    }

    private func wireSessionCallbacks(
        _ newSession: any BLELinkSessionProtocol,
        peripheralID: UUID,
        epoch: UInt64
    ) {
        newSession.onStateChanged = { [weak self] newState in
            self?.queue.async { [weak self] in
                guard let self, self.connectionEpoch == epoch else { return }
                switch newState {
                case .awaitingPowerOn(let name, let id):
                    self.emitState(.awaitingPowerOn(peripheralName: name, peripheralID: id))
                case .connecting(let name, let id):
                    self.emitState(.connecting(peripheralName: name, peripheralID: id))
                case .connected(let name, let id):
                    self.connectAttemptInFlight = false
                    self.lock.withLock { self._connectedDeviceID = id }
                    self.emitState(.connected(peripheralName: name, peripheralID: id))
                case .reconnecting(let reason):
                    if self.running && !self.connectAttemptInFlight {
                        self.handleSessionDrop(reason: reason)
                    }
                case .failed(let reason):
                    if self.connectAttemptInFlight {
                        return
                    }
                    if self.running {
                        self.handleSessionDrop(reason: reason)
                    } else {
                        self.emitState(.failed(reason: reason))
                    }
                case .idle:
                    if self.running && self.session != nil && !self.connectAttemptInFlight {
                        self.handleSessionDrop(reason: "连接断开")
                    }
                case .bluetoothUnavailable(let detail):
                    self.connectAttemptInFlight = false
                    self.teardownConnection()
                    self.emitState(.bluetoothUnavailable(detail))
                default:
                    break
                }
            }
        }

        newSession.onCharacteristicsDiscovered = { [weak self] _ in
            self?.queue.async { [weak self] in
                guard let self, self.connectionEpoch == epoch, self.running else { return }
                self.onSessionReady()
            }
        }

        newSession.onValueReceived = { [weak self] charUUID, data in
            self?.queue.async { [weak self] in
                guard let self, self.connectionEpoch == epoch, self.running else { return }
                self.handleIncomingData(data, characteristicUUID: charUUID)
            }
        }

        newSession.onWriteFailure = { [weak self] charUUID, message in
            self?.queue.async { [weak self] in
                guard let self, self.connectionEpoch == epoch else { return }
                self.emitLog("写入特征 \(charUUID) 失败: \(message)")
            }
        }

        newSession.onLog = { [weak self] message in
            self?.emitLog(message)
        }
    }

    private func onSessionReady() {
        driver.resetSession()
        lastRxUptime = ProcessInfo.processInfo.systemUptime
        latestSpeedKmh = nil
        latestPowerWatts = nil
        frameUptimes.removeAll()

        let handshakes = driver.initialHandshakeCommands()
        for (idx, cmd) in handshakes.enumerated() {
            if idx == 0 {
                sendCommand(cmd)
            } else {
                let epoch = connectionEpoch
                queue.asyncAfter(deadline: .now() + .milliseconds(70 * idx)) { [weak self] in
                    guard let self, self.connectionEpoch == epoch, self.running else { return }
                    self.sendCommand(cmd)
                }
            }
        }

        startPollLoop(intervalMs: driver.defaultPollIntervalMs)
        startWatchdogTimer()
    }

    private func sendCommand(_ data: Data) {
        guard let session else { return }
        do {
            try session.write(data, auditFrame: data, to: driver.linkProfile.writeCharacteristicUUIDs.first)
        } catch {
            emitLog("控制器指令发送失败: \(error.localizedDescription)")
        }
    }

    private func startPollLoop(intervalMs: Int) {
        let clamped = max(50, min(2000, intervalMs))
        if activePollIntervalMs == clamped && pollTimer != nil {
            return
        }
        pollTimer?.cancel()
        activePollIntervalMs = clamped

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(clamped), repeating: .milliseconds(clamped))
        let epoch = connectionEpoch
        timer.setEventHandler { [weak self] in
            guard let self, self.connectionEpoch == epoch, self.running else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let (spd, pwr) = (self.latestSpeedKmh, self.latestPowerWatts)
            if let poll = self.driver.pollCommand(speedKmh: spd, powerWatts: pwr, nowUptime: now) {
                self.sendCommand(poll.command)
                let nextInterval = max(50, min(2000, poll.suggestedIntervalMs))
                if nextInterval != self.activePollIntervalMs {
                    self.startPollLoop(intervalMs: nextInterval)
                }
            }
        }
        pollTimer = timer
        timer.resume()
    }

    private func startWatchdogTimer() {
        watchdogTimer?.cancel()
        let checkMs = max(50, min(1000, Int((watchdogTimeoutSeconds / 3.0) * 1000.0)))
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + .milliseconds(checkMs), repeating: .milliseconds(checkMs))
        let epoch = connectionEpoch
        timer.setEventHandler { [weak self] in
            guard let self, self.connectionEpoch == epoch, self.running else { return }
            let now = ProcessInfo.processInfo.systemUptime
            if (now - self.lastRxUptime) > self.watchdogTimeoutSeconds {
                self.emitLog("控制器响应超时 (\(String(format: "%.1f", self.watchdogTimeoutSeconds))s)，触发看门狗重连")
                self.handleSessionDrop(reason: "通信超时")
            }
        }
        watchdogTimer = timer
        timer.resume()
    }

    private func handleIncomingData(_ data: Data, characteristicUUID: String) {
        let nowUptime = ProcessInfo.processInfo.systemUptime
        let nowDate = Date()
        let observations = driver.ingestNotification(
            data: data,
            characteristicUUID: characteristicUUID,
            timestamp: nowDate,
            uptime: nowUptime
        )
        guard !observations.isEmpty else { return }

        lastRxUptime = nowUptime
        retryAttempt = 0
        hasReceivedFrameInSession = true

        let obsCallback = lock.withLock { _onObservation }
        for var obs in observations {
            if let spd = obs.speedKmh, spd.isFinite {
                latestSpeedKmh = spd
            }
            if let pwr = obs.powerWatts, pwr.isFinite {
                latestPowerWatts = pwr
            }
            obs.powerEvidence = enrichPowerEvidence(for: obs)
            obsCallback?(obs)

            frameUptimes.append(obs.observedUptime)
            let cutoff = obs.observedUptime - 2.0
            frameUptimes.removeAll { $0 < cutoff }
            let fps = Double(frameUptimes.count) / 2.0
            let (totalValid, statsCallback) = lock.withLock { () -> (Int, (@Sendable (Double, Int) -> Void)?) in
                _frameRateHz = fps
                _validFrames += 1
                return (_validFrames, _onStatsChanged)
            }
            statsCallback?(fps, totalValid)
        }
    }

    private func enrichPowerEvidence(for obs: TelemetryObservation) -> PowerEvidence {
        if driver.linkProfile.isAlwaysPowered {
            if let existing = obs.powerEvidence, existing.tier == .motionDerived {
                return existing
            }
            let rpmActive = obs.motorRPM.map { $0 != 0 } ?? false
            let powerActive = obs.powerWatts.map { $0.isFinite && abs($0) >= 30.0 } ?? false
            let speedActive = obs.speedKmh.map { $0.isFinite && $0 >= 2.0 } ?? false
            let isActiveMotion = rpmActive || powerActive || speedActive
            return PowerEvidence(
                origin: obs.origin,
                state: isActiveMotion ? .on : .off,
                tier: .motionDerived,
                observedUptime: obs.observedUptime,
                reason: isActiveMotion ? "always_powered_motion" : "always_powered_idle"
            )
        }
        if let existing = obs.powerEvidence {
            return existing
        }
        return PowerEvidence(
            origin: obs.origin,
            state: .on,
            tier: .ignitionSwitched,
            observedUptime: obs.observedUptime,
            reason: "controller_frame"
        )
    }

    private func handleSessionDrop(reason: String) {
        let shouldEmitOffEvidence = running && hasReceivedFrameInSession && !driver.linkProfile.isAlwaysPowered
        teardownConnection()
        if shouldEmitOffEvidence {
            let now = ProcessInfo.processInfo.systemUptime
            let origin = TelemetryOrigin(
                domain: .controller,
                pluginID: driver.pluginID,
                displayLabel: driver.displayName
            )
            let offObs = TelemetryObservation(
                origin: origin,
                observedUptime: now,
                powerEvidence: PowerEvidence(
                    origin: origin,
                    state: .off,
                    tier: .ignitionSwitched,
                    observedUptime: now,
                    reason: "controller_disconnected"
                )
            )
            let obsCallback = lock.withLock { _onObservation }
            obsCallback?(offObs)
        }
        if running {
            scheduleReconnect(reason: reason)
        }
    }

    private func teardownConnection() {
        connectionEpoch &+= 1
        connectAttemptInFlight = false
        connectTask?.cancel()
        connectTask = nil
        pollTimer?.cancel()
        pollTimer = nil
        watchdogTimer?.cancel()
        watchdogTimer = nil
        activePollIntervalMs = 0

        if let s = session {
            s.onStateChanged = nil
            s.onCharacteristicsDiscovered = nil
            s.onValueReceived = nil
            s.onWriteFailure = nil
            s.onLog = nil
            broker.invalidateSession(s, for: .controller)
        }
        session = nil

        if let leasedID = leasedPeripheralID {
            broker.releaseLease(peripheralID: leasedID, for: .controller)
            leasedPeripheralID = nil
        }

        lock.withLock {
            _connectedDeviceID = nil
        }
        hasReceivedFrameInSession = false
        driver.resetSession()
    }

    private func scheduleReconnect(reason: String) {
        guard running else { return }
        reconnectWorkItem?.cancel()
        retryAttempt = min(retryAttempt + 1, 5)
        let delay = min(maxBackoffSeconds, backoffBaseSeconds * pow(1.5, Double(retryAttempt - 1)))
        emitState(.reconnecting(reason: reason))
        emitLog(String(format: "%@断开（%@），%.2f 秒后重连…", driver.displayName, reason, delay))

        let item = DispatchWorkItem { [weak self] in
            guard let self, self.running, self.session == nil else { return }
            self.beginConnectOrScan()
        }
        reconnectWorkItem = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func emitState(_ newState: BLELinkSessionState) {
        let callback = lock.withLock { () -> (@Sendable (BLELinkSessionState) -> Void)? in
            _state = newState
            return _onStateChanged
        }
        callback?(newState)
    }

    private func emitLog(_ message: String) {
        logger?.log(message, category: "CTRL")
        let callback = lock.withLock { _onLog }
        callback?(message)
    }
}
