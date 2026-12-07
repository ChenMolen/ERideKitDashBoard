import ERideDomain
import Foundation

/// Slot 1 (`VehicleHeadPlugin`) adapter for unencrypted Xiaomi M365 / legacy `55 AA` & `5A A5`
/// scooter telemetry over Nordic UART (`6E400001-B5A3-F393-E0A9-E50E24DCCA9E`).
/// Strictly read-only (no Mi-Auth pairing flow, no control writes).
public final class M365VehicleHeadPlugin: VehicleHeadPlugin, @unchecked Sendable {
    public static let pluginID = "vehicle.m365"
    public static let nordicServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let nordicWriteUUID = "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let nordicNotifyUUID = "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let ninebotServiceUUID = "6E400001-0000-0000-006E-696E65626F74"
    public static let deviceNameUUID = "00002A00-0000-1000-8000-00805F9B34FB"

    public static let excludedKeywords: [String] = [
        "NINEBOT", "NB-", "NB_", "SEGWAY", "FZ", "MZ",
        "FARD", "LINGBO", "LBMC", "JK-", "JIKONG", "ANT-", "DALY", "DL-", "JBD"
    ]
    private static let ninebotManufacturerIDs: Set<UInt16> = [0x4E42, 0x4E43, 0x1F0F]
    private static let m365NameTokens: [String] = ["MISCOOTER", "M365", "MI ELECTRIC", "MI SCOOTER", "MIJIA"]

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .vehicleHead,
        displayName: "小米 M365 / 兼容车机",
        summary: "55 AA / 5A A5 明文只读遥测（免配对，无写入）",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: false
    )

    public let pluginID: String = M365VehicleHeadPlugin.pluginID
    public let displayName: String = "小米 M365 / 兼容车机"

    // MARK: - Thread-Safe Public State & Callbacks

    private let stateLock = NSLock()
    private var _config: M365VehicleConfig
    private var _effectiveBoundPeripheralID: UUID?
    private var _effectiveBoundPeripheralName: String?
    private var _isConnected = false
    private var _isAuthenticated = false
    private var _statusText = "未连接"
    private var _latestTelemetry = M365TelemetryState()

    private var _onObservation: (@Sendable (TelemetryObservation) -> Void)?
    private var _onConnectionStateChanged: (@Sendable (BLELinkSessionState, String) -> Void)?
    private var _onLog: (@Sendable (String) -> Void)?

    public var onObservation: (@Sendable (TelemetryObservation) -> Void)? {
        get { stateLock.withLock { _onObservation } }
        set { stateLock.withLock { _onObservation = newValue } }
    }
    public var onConnectionStateChanged: (@Sendable (BLELinkSessionState, String) -> Void)? {
        get { stateLock.withLock { _onConnectionStateChanged } }
        set { stateLock.withLock { _onConnectionStateChanged = newValue } }
    }
    public var onLog: (@Sendable (String) -> Void)? {
        get { stateLock.withLock { _onLog } }
        set { stateLock.withLock { _onLog = newValue } }
    }
    public var isConnected: Bool { stateLock.withLock { _isConnected } }
    public var isAuthenticated: Bool { stateLock.withLock { _isAuthenticated } }
    public var statusText: String { stateLock.withLock { _statusText } }
    public var latestTelemetry: M365TelemetryState { stateLock.withLock { _latestTelemetry } }

    public var linkProfile: BLELinkProfile {
        BLELinkProfile(
            slotID: .vehicleHead,
            pluginID: pluginID,
            serviceUUIDs: [Self.nordicServiceUUID],
            excludedServiceUUIDs: [Self.ninebotServiceUUID],
            excludedNameKeywords: Self.excludedKeywords,
            notifyCharacteristicUUIDs: [Self.nordicNotifyUUID],
            writeCharacteristicUUIDs: [Self.nordicWriteUUID],
            readCharacteristicUUIDs: [Self.deviceNameUUID],
            preSubscribeAuthWrite: nil,
            isAlwaysPowered: false,
            gattSettleDelaySeconds: 0.25,
            requiresUnfilteredForegroundScan: true,
            silentWriteFlipTimeoutSeconds: 2.5
        )
    }

    // MARK: - Serial Operational State (bleQueue only)

    private let bleQueue = DispatchQueue(label: "com.eridekit.m365.vehicle", qos: .userInitiated)
    private var running = false
    private var sessionEpoch: UInt64 = 0
    private var profile: VehicleProfile?
    private var config: M365VehicleConfig
    private var boundPeripheralID: UUID?
    private var boundPeripheralName: String?
    private var broker: (any BLERadioBrokerProtocol)?
    private var logger: (any RideLoggerProtocol)?
    private var linkSession: (any BLELinkSessionProtocol)?
    private var leasedPeripheralID: UUID?

    private let assembler: M365FrameAssembler
    private var preferredTxVariant: M365FrameVariant = .classic55AA
    private var currentTelemetry = M365TelemetryState()
    private var cachedScanName = ""
    private var cachedGattName = ""
    private var notifyReady = false
    private var receivedValidTelemetryFrame = false
    private var connectAttemptInFlight = false
    private var lastPublishedState: BLELinkSessionState = .idle

    private var gattSettleWorkItem: DispatchWorkItem?
    private var pollWorkItem: DispatchWorkItem?
    private var requestTimeoutWorkItem: DispatchWorkItem?
    private var reconnectWorkItem: DispatchWorkItem?
    private var connectTask: Task<Void, Never>?

    private var inFlightField: M365RegisterField?
    private var pollIndex = 0
    private var consecutiveTimeouts = 0
    private var reconnectAttempt = 0
    private var fieldFailCounts: [M365RegisterField: Int] = [:]
    private var fieldCooldownUntil: [M365RegisterField: TimeInterval] = [:]

    public init(config: M365VehicleConfig = M365VehicleConfig()) {
        self._config = config
        self.config = config
        self._effectiveBoundPeripheralID = config.boundPeripheralID
        self._effectiveBoundPeripheralName = config.boundPeripheralName
        self.boundPeripheralID = config.boundPeripheralID
        self.boundPeripheralName = config.boundPeripheralName
        self.assembler = M365FrameAssembler(variant: config.frameVariant)
        self.preferredTxVariant = (config.frameVariant == .extended5AA5) ? .extended5AA5 : .classic55AA
    }

    deinit {
        connectTask?.cancel()
        gattSettleWorkItem?.cancel()
        pollWorkItem?.cancel()
        requestTimeoutWorkItem?.cancel()
        reconnectWorkItem?.cancel()
        let session = linkSession
        let activeBroker = broker
        let pid = leasedPeripheralID
        bleQueue.async {
            activeBroker?.stopScan(for: .vehicleHead)
            session?.onStateChanged = nil
            session?.onCharacteristicsDiscovered = nil
            session?.onValueReceived = nil
            session?.onWriteFailure = nil
            session?.onLog = nil
            if let session {
                if let activeBroker { activeBroker.invalidateSession(session, for: .vehicleHead) }
                else { session.disconnect() }
            }
            if let pid { activeBroker?.releaseLease(peripheralID: pid, for: .vehicleHead) }
        }
    }

    // MARK: - VehicleHeadPlugin

    public func matchConfidence(for peripheral: BLEDiscoveredPeripheral) -> Int {
        let services = Set(peripheral.advertisedServiceUUIDs.map(Self.normalizeUUID))
        if services.contains(Self.ninebotServiceUUID) { return 0 }

        if let mfr = peripheral.manufacturerData {
            let mfrBytes = [UInt8](mfr)
            if mfrBytes.count >= 2 {
                let be = (UInt16(mfrBytes[0]) << 8) | UInt16(mfrBytes[1])
                let le = (UInt16(mfrBytes[1]) << 8) | UInt16(mfrBytes[0])
                if Self.ninebotManufacturerIDs.contains(be) || Self.ninebotManufacturerIDs.contains(le) { return 0 }
            }
        }

        let candidateNames = [peripheral.localName ?? "", peripheral.name]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }
        if candidateNames.contains(where: Self.containsExcludedNameKeyword) { return 0 }

        let boundID = stateLock.withLock { _effectiveBoundPeripheralID }
        if let boundID, boundID == peripheral.id { return 100 }

        let hasM365Token = candidateNames.contains { upper in
            Self.m365NameTokens.contains(where: { upper.contains($0) })
        }
        guard hasM365Token else { return 0 }
        return services.contains(Self.nordicServiceUUID) ? 90 : 75
    }

    public func start(
        profile: VehicleProfile,
        broker: any BLERadioBrokerProtocol,
        secretStore: any SecretStoreProtocol,
        logger: any RideLoggerProtocol
    ) {
        _ = secretStore
        let decodedConfig = M365VehicleConfig.decode(from: profile, pluginID: pluginID)
        let binding = Self.resolveSlotBinding(profile: profile, config: decodedConfig)
        stateLock.withLock {
            _config = decodedConfig
            _effectiveBoundPeripheralID = binding.id
            _effectiveBoundPeripheralName = binding.name
        }

        bleQueue.async { [weak self] in
            guard let self else { return }
            self.teardownLinkOnQueue(userInitiated: false)
            self.running = true
            self.sessionEpoch &+= 1
            self.profile = profile
            self.config = decodedConfig
            self.boundPeripheralID = binding.id
            self.boundPeripheralName = binding.name
            self.assembler.setVariant(decodedConfig.frameVariant)
            self.preferredTxVariant = (decodedConfig.frameVariant == .extended5AA5) ? .extended5AA5 : .classic55AA
            self.broker = broker
            self.logger = logger
            self.reconnectAttempt = 0
            if decodedConfig.autoConnect {
                self.beginAutoConnectOnQueue()
            } else {
                self.publishConnectionStateOnQueue(.idle, authenticated: false, statusText: "未连接")
            }
        }
    }

    public func stop() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.running = false
            self.sessionEpoch &+= 1
            self.broker?.stopScan(for: .vehicleHead)
            self.teardownLinkOnQueue(userInitiated: true)
            self.emitStandbyPowerObservationOnQueue(reason: "M365 车机已停止")
            self.broker = nil
            self.logger = nil
        }
    }

    public func connect(deviceID: UUID) {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.running = true
            self.reconnectAttempt = 0
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.connectOnQueue(deviceID: deviceID, mode: .interactive())
        }
    }

    public func triggerManualConnect() {
        bleQueue.async { [weak self] in
            guard let self, self.running, self.linkSession == nil else { return }
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.reconnectAttempt = 0
            self.beginAutoConnectOnQueue()
        }
    }

    public func nudgeReconnectIfNeeded() {
        bleQueue.async { [weak self] in
            guard let self, self.running, self.config.autoConnect,
                  let broker = self.broker, broker.bluetoothAvailable, self.linkSession == nil else { return }
            let shouldWake: Bool
            if self.reconnectWorkItem != nil {
                shouldWake = true
            } else {
                switch self.lastPublishedState {
                case .bluetoothUnavailable, .reconnecting, .failed, .idle: shouldWake = true
                case .scanning, .awaitingPowerOn, .connecting, .connected: shouldWake = false
                }
            }
            guard shouldWake else { return }
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.reconnectAttempt = 0
            self.beginAutoConnectOnQueue()
        }
    }

    public func reloadConfiguration(profile: VehicleProfile) {
        let decodedConfig = M365VehicleConfig.decode(from: profile, pluginID: pluginID)
        let binding = Self.resolveSlotBinding(profile: profile, config: decodedConfig)
        stateLock.withLock {
            _config = decodedConfig
            _effectiveBoundPeripheralID = binding.id
            _effectiveBoundPeripheralName = binding.name
        }

        bleQueue.async { [weak self] in
            guard let self else { return }
            let previousAutoConnect = self.config.autoConnect
            self.profile = profile
            self.config = decodedConfig
            self.boundPeripheralID = binding.id
            self.boundPeripheralName = binding.name
            self.assembler.setVariant(decodedConfig.frameVariant)
            if decodedConfig.frameVariant != .auto { self.preferredTxVariant = decodedConfig.frameVariant }

            if previousAutoConnect && !decodedConfig.autoConnect {
                if !self.receivedValidTelemetryFrame && !self.isConnected {
                    self.broker?.stopScan(for: .vehicleHead)
                    self.teardownLinkOnQueue(userInitiated: false)
                    self.publishConnectionStateOnQueue(.idle, authenticated: false, statusText: "未连接")
                }
            } else if !previousAutoConnect && decodedConfig.autoConnect && self.running && self.linkSession == nil {
                self.reconnectAttempt = 0
                self.beginAutoConnectOnQueue()
            }
        }
    }

    // MARK: - Internal Connection Lifecycle (bleQueue)

    private func beginAutoConnectOnQueue() {
        guard running, let broker else { return }
        guard broker.bluetoothAvailable else {
            publishConnectionStateOnQueue(.bluetoothUnavailable(broker.bluetoothStateDescription), authenticated: false, statusText: broker.bluetoothStateDescription)
            return
        }
        if let boundID = boundPeripheralID {
            connectOnQueue(deviceID: boundID, mode: .awaitPowerOn())
            return
        }
        let connected = broker.retrieveSystemConnectedPeripherals(serviceUUIDs: linkProfile.serviceUUIDs)
        if let best = connected.map({ ($0, matchConfidence(for: $0)) }).filter({ $0.1 >= 75 }).max(by: { $0.1 < $1.1 })?.0 {
            connectOnQueue(deviceID: best.id, mode: .interactive())
            return
        }
        startAutoConnectScanOnQueue(checkCached: true)
    }

    private func startAutoConnectScanOnQueue(checkCached: Bool) {
        guard running, let broker else { return }
        broker.onDiscoveredPeripheralsChanged = { [weak self] peripherals in
            self?.bleQueue.async { [weak self] in self?.handleDiscoveredPeripheralsOnQueue(peripherals) }
        }
        publishConnectionStateOnQueue(.scanning, authenticated: false, statusText: "扫描 M365 车辆…")
        broker.startScan(for: .vehicleHead, profile: linkProfile, allowDuplicates: false)
        if checkCached { handleDiscoveredPeripheralsOnQueue(broker.discoveredPeripherals) }
    }

    private func handleDiscoveredPeripheralsOnQueue(_ peripherals: [BLEDiscoveredPeripheral]) {
        guard running, linkSession == nil else { return }
        guard let target = peripherals.map({ ($0, matchConfidence(for: $0)) }).filter({ $0.1 >= 75 }).max(by: { $0.1 < $1.1 })?.0 else {
            return
        }
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        broker?.stopScan(for: .vehicleHead)
        connectOnQueue(deviceID: target.id, mode: .interactive())
    }

    private func connectOnQueue(deviceID: UUID, mode: BLELinkConnectMode) {
        guard running, let broker else { return }
        teardownLinkOnQueue(userInitiated: false)

        guard broker.acquireLease(peripheralID: deviceID, for: .vehicleHead) else {
            publishConnectionStateOnQueue(.failed(reason: "M365 车机蓝牙租约被其他槽位占用"), authenticated: false, statusText: "蓝牙租约冲突")
            return
        }
        leasedPeripheralID = deviceID
        broker.stopScan(for: .vehicleHead)

        let session: any BLELinkSessionProtocol
        do {
            session = try broker.openSession(slot: .vehicleHead, profile: linkProfile, permission: .readOnlyTelemetry, guardPolicy: M365CommandGuardPolicy.readOnly)
        } catch {
            broker.releaseLease(peripheralID: deviceID, for: .vehicleHead)
            leasedPeripheralID = nil
            publishConnectionStateOnQueue(.failed(reason: error.localizedDescription), authenticated: false, statusText: "打开会话失败")
            return
        }

        linkSession = session
        connectAttemptInFlight = true
        let epoch = sessionEpoch
        let displayHint = (boundPeripheralName?.isEmpty == false ? boundPeripheralName : nil) ?? "M365"
        cachedScanName = displayHint
        cachedGattName = ""

        switch mode {
        case .awaitPowerOn:
            publishConnectionStateOnQueue(.awaitingPowerOn(peripheralName: displayHint, peripheralID: deviceID), authenticated: false, statusText: "等待 \(displayHint) 通电…")
        case .interactive:
            publishConnectionStateOnQueue(.connecting(peripheralName: displayHint, peripheralID: deviceID), authenticated: false, statusText: "正在连接 \(displayHint)…")
        }

        session.onStateChanged = { [weak self] newState in
            self?.bleQueue.async { [weak self] in self?.handleLinkStateChangedOnQueue(newState, epoch: epoch) }
        }
        session.onCharacteristicsDiscovered = { [weak self] chars in
            self?.bleQueue.async { [weak self] in self?.handleCharacteristicsDiscoveredOnQueue(chars, epoch: epoch) }
        }
        session.onValueReceived = { [weak self] charUUID, data in
            self?.bleQueue.async { [weak self] in self?.handleValueReceivedOnQueue(charUUID: charUUID, data: data, epoch: epoch) }
        }
        session.onWriteFailure = { [weak self] charUUID, message in
            self?.bleQueue.async { [weak self] in
                guard let self, self.sessionEpoch == epoch else { return }
                self.emitLogOnQueue("M365 BLE 写入失败 (\(charUUID))：\(message)")
            }
        }
        session.onLog = { [weak self] text in
            self?.bleQueue.async { [weak self] in
                guard let self, self.sessionEpoch == epoch else { return }
                self.emitLogOnQueue(text)
            }
        }

        connectTask?.cancel()
        connectTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let canProceed: Bool = await withCheckedContinuation { cont in
                guard let self else { cont.resume(returning: false); return }
                self.bleQueue.async { [weak self] in
                    guard let self, !Task.isCancelled, self.running, self.sessionEpoch == epoch, self.linkSession === session else {
                        cont.resume(returning: false); return
                    }
                    cont.resume(returning: true)
                }
            }
            guard canProceed, !Task.isCancelled else { return }
            do {
                try await session.connect(peripheralID: deviceID, mode: mode)
                self?.bleQueue.async { [weak self] in
                    guard let self, self.running, self.sessionEpoch == epoch, self.linkSession === session else { return }
                    self.connectAttemptInFlight = false
                    let currentChars = session.discoveredCharacteristics
                    if !currentChars.isEmpty { self.handleCharacteristicsDiscoveredOnQueue(currentChars, epoch: epoch) }
                }
            } catch {
                guard let self else { session.disconnect(); return }
                self.bleQueue.async { [weak self] in
                    guard let self, self.running, self.sessionEpoch == epoch, self.linkSession === session else {
                        session.disconnect(); return
                    }
                    self.connectAttemptInFlight = false
                    let kind = (error as? any BLELinkErrorClassifiable)?.bleLinkErrorKind
                    switch kind {
                    case .cancelled:
                        return
                    case .bluetoothUnavailable:
                        let detail = self.broker?.bluetoothStateDescription ?? error.localizedDescription
                        self.teardownLinkOnQueue(userInitiated: false)
                        self.publishConnectionStateOnQueue(.bluetoothUnavailable(detail), authenticated: false, statusText: detail)
                    case .peripheralNotFound:
                        if case .awaitPowerOn = mode {
                            self.emitLogOnQueue("系统蓝牙缓存未命中已绑定 M365，切回扫描等待通电")
                            self.teardownLinkOnQueue(userInitiated: false)
                            self.startAutoConnectScanOnQueue(checkCached: false)
                        } else {
                            self.emitLogOnQueue("M365 连接失败：\(error.localizedDescription)")
                            self.scheduleReconnectOnQueue(reason: error.localizedDescription)
                        }
                    default:
                        self.emitLogOnQueue("M365 连接失败：\(error.localizedDescription)")
                        self.scheduleReconnectOnQueue(reason: error.localizedDescription)
                    }
                }
            }
        }
    }

    private func handleLinkStateChangedOnQueue(_ state: BLELinkSessionState, epoch: UInt64) {
        guard sessionEpoch == epoch else { return }
        switch state {
        case .awaitingPowerOn(let name, _):
            cachedScanName = name
            publishConnectionStateOnQueue(state, authenticated: false, statusText: "等待 \(name) 通电…")
        case .connecting(let name, _):
            cachedScanName = name
            publishConnectionStateOnQueue(state, authenticated: false, statusText: "正在连接 \(name)…")
        case .connected(let name, _):
            connectAttemptInFlight = false
            cachedScanName = name
            reconnectAttempt = 0
            publishConnectionStateOnQueue(state, authenticated: receivedValidTelemetryFrame, statusText: receivedValidTelemetryFrame ? "已连接 \(name)" : "已连 \(name)（等待遥测帧）")
            let currentChars = linkSession?.discoveredCharacteristics ?? [:]
            if !currentChars.isEmpty { handleCharacteristicsDiscoveredOnQueue(currentChars, epoch: epoch) }
        case .failed(let reason):
            if !connectAttemptInFlight && running { scheduleReconnectOnQueue(reason: reason) }
        case .reconnecting(let reason):
            if !connectAttemptInFlight && running { scheduleReconnectOnQueue(reason: reason) }
        case .bluetoothUnavailable(let detail):
            connectAttemptInFlight = false
            teardownLinkOnQueue(userInitiated: false)
            publishConnectionStateOnQueue(state, authenticated: false, statusText: detail)
        case .idle:
            if !connectAttemptInFlight && running && (notifyReady || receivedValidTelemetryFrame) {
                scheduleReconnectOnQueue(reason: "连接断开")
            }
        default:
            publishConnectionStateOnQueue(state, authenticated: receivedValidTelemetryFrame, statusText: state.statusText)
        }
    }

    private func handleCharacteristicsDiscoveredOnQueue(_ chars: [String: [String]], epoch: UInt64) {
        guard sessionEpoch == epoch, let session = linkSession else { return }
        let allChars = Set(chars.values.joined().map(Self.normalizeUUID))
        guard allChars.contains(Self.nordicNotifyUUID), allChars.contains(Self.nordicWriteUUID), !notifyReady else { return }

        notifyReady = true
        session.setNotifyEnabled(true, characteristicUUID: Self.nordicNotifyUUID)
        if allChars.contains(Self.deviceNameUUID) { session.readValue(characteristicUUID: Self.deviceNameUUID) }
        assembler.reset()
        gattSettleWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.running, self.sessionEpoch == epoch else { return }
            self.sendNextPollOnQueue(epoch: epoch)
        }
        gattSettleWorkItem = item
        bleQueue.asyncAfter(deadline: .now() + linkProfile.gattSettleDelaySeconds, execute: item)
    }

    private func handleValueReceivedOnQueue(charUUID: String, data: Data, epoch: UInt64) {
        guard sessionEpoch == epoch, !data.isEmpty else { return }
        let norm = Self.normalizeUUID(charUUID)
        if norm == Self.deviceNameUUID {
            if let name = String(data: data, encoding: .utf8), !name.isEmpty { cachedGattName = name }
            return
        }
        guard norm == Self.nordicNotifyUUID else { return }

        let frames = assembler.feed(data)
        guard !frames.isEmpty else { return }
        let now = ProcessInfo.processInfo.systemUptime
        var decodedAny = false
        for frame in frames {
            if config.frameVariant == .auto { preferredTxVariant = frame.variant }
            if let matchedField = currentTelemetry.applyFrame(frame, nowUptime: now) {
                decodedAny = true
                consecutiveTimeouts = 0
                fieldFailCounts[matchedField] = 0
                if inFlightField == matchedField {
                    inFlightField = nil
                    requestTimeoutWorkItem?.cancel()
                    requestTimeoutWorkItem = nil
                    scheduleNextPollOnQueue(delay: pollIntervalSeconds(), epoch: epoch)
                }
            }
        }
        guard decodedAny else { return }

        if notifyReady && !receivedValidTelemetryFrame {
            receivedValidTelemetryFrame = true
            let name = currentConnectedNameOnQueue()
            if let pid = leasedPeripheralID {
                publishConnectionStateOnQueue(.connected(peripheralName: name, peripheralID: pid), authenticated: true, statusText: "已连接 \(name)")
            } else {
                stateLock.withLock { _isAuthenticated = true }
            }
        }
        let snapshot = currentTelemetry
        stateLock.withLock { _latestTelemetry = snapshot }
        emitTelemetryObservationOnQueue(uptime: now)
    }

    // MARK: - Read-Only Polling Loop

    private func scheduleNextPollOnQueue(delay: TimeInterval, epoch: UInt64) {
        pollWorkItem?.cancel()
        guard running, sessionEpoch == epoch, notifyReady else { return }
        let item = DispatchWorkItem { [weak self] in self?.sendNextPollOnQueue(epoch: epoch) }
        pollWorkItem = item
        bleQueue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func sendNextPollOnQueue(epoch: UInt64) {
        guard running, sessionEpoch == epoch, notifyReady, inFlightField == nil, let session = linkSession else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let fields = activePollFields()
        guard !fields.isEmpty else { return }

        var chosen: M365RegisterField?
        for offset in 0..<fields.count {
            let idx = (pollIndex + offset) % fields.count
            let candidate = fields[idx]
            if let until = fieldCooldownUntil[candidate], now < until { continue }
            chosen = candidate
            pollIndex = (idx + 1) % fields.count
            break
        }
        guard let field = chosen else { scheduleNextPollOnQueue(delay: 1.0, epoch: epoch); return }

        let txVariant: M365FrameVariant = (config.frameVariant == .auto) ? preferredTxVariant : config.frameVariant
        let wire = field.makeReadFrame(variant: txVariant).encode()
        let policyResult = M365CommandGuardPolicy.readOnly.validateOutbound(wire, permission: .readOnlyTelemetry)
        guard policyResult.isAllowed else {
            if case .rejected(let reason) = policyResult { emitLogOnQueue("M365 安全策略拦截出站读帧：\(reason)") }
            scheduleNextPollOnQueue(delay: pollIntervalSeconds(), epoch: epoch)
            return
        }

        do {
            try session.write(wire, auditFrame: wire, to: Self.nordicWriteUUID)
            inFlightField = field
            requestTimeoutWorkItem?.cancel()
            let timeoutItem = DispatchWorkItem { [weak self] in self?.handlePollTimeoutOnQueue(field: field, epoch: epoch) }
            requestTimeoutWorkItem = timeoutItem
            bleQueue.asyncAfter(deadline: .now() + 1.5, execute: timeoutItem)
        } catch {
            emitLogOnQueue("M365 只读轮询发送失败：\(error.localizedDescription)")
            scheduleNextPollOnQueue(delay: 1.0, epoch: epoch)
        }
    }

    private func handlePollTimeoutOnQueue(field: M365RegisterField, epoch: UInt64) {
        guard sessionEpoch == epoch, inFlightField == field else { return }
        inFlightField = nil
        currentTelemetry.failedReads += 1
        let fails = (fieldFailCounts[field] ?? 0) + 1
        fieldFailCounts[field] = fails
        if field.isOptional && fails >= 3 {
            fieldCooldownUntil[field] = ProcessInfo.processInfo.systemUptime + min(60.0, 10.0 * Double(fails - 2))
        } else {
            consecutiveTimeouts += 1
        }
        let snapshot = currentTelemetry
        stateLock.withLock { _latestTelemetry = snapshot }
        if consecutiveTimeouts >= 12 {
            emitLogOnQueue("M365 BLE 连续超时过多，重连恢复会话")
            scheduleReconnectOnQueue(reason: "轮询超时")
            return
        }
        scheduleNextPollOnQueue(delay: pollIntervalSeconds(), epoch: epoch)
    }

    private func activePollFields() -> [M365RegisterField] {
        let escFields: [M365RegisterField] = [.escMotorInfo, .escSpeed, .escRemainingRange, .escRidingTime, .escLockStatus]
        return config.pollBMS
            ? escFields + [.bmsRemainingCapacity, .bmsBatteryPercent, .bmsCurrent, .bmsVoltage, .bmsTemperatures]
            : escFields
    }

    private func pollIntervalSeconds() -> TimeInterval {
        TimeInterval(M365VehicleConfig.clampPollIntervalMs(config.pollIntervalMs)) / 1000.0
    }

    // MARK: - Observation & State Publishing

    private func emitTelemetryObservationOnQueue(uptime: TimeInterval) {
        let origin = TelemetryOrigin(domain: .vehicleHead, pluginID: pluginID, displayLabel: displayName)
        let evidence: PowerEvidence
        if receivedValidTelemetryFrame, let mainPowerOn = currentTelemetry.mainPowerOn {
            evidence = PowerEvidence(origin: origin, state: mainPowerOn ? .on : .off, tier: .ignitionSwitched, observedUptime: uptime, reason: mainPowerOn ? "M365 车机已解锁通电" : "M365 车机处于锁车/待机状态")
        } else {
            evidence = PowerEvidence(origin: origin, state: .unknown, tier: .ineligible, observedUptime: uptime, reason: "等待 M365 ESC 遥测确认通电状态")
        }

        var diag: [String: String] = [
            "m365.successfulReads": "\(currentTelemetry.successfulReads)",
            "m365.failedReads": "\(currentTelemetry.failedReads)",
            "m365.variant": preferredTxVariant.rawValue
        ]
        if let odo = currentTelemetry.odometerMeters { diag["m365.odometerMeters"] = "\(odo)" }
        if let t1 = currentTelemetry.bmsTemp1C { diag["m365.bmsTemp1C"] = String(format: "%.1f", t1) }
        if let t2 = currentTelemetry.bmsTemp2C { diag["m365.bmsTemp2C"] = String(format: "%.1f", t2) }
        if let cap = currentTelemetry.remainingCapacityMah { diag["m365.remainingCapacityMah"] = String(format: "%.0f", cap) }

        let observation = TelemetryObservation(
            origin: origin, observedUptime: uptime, timestamp: Date(),
            speedKmh: currentTelemetry.speedKmh, lineCurrentAmps: currentTelemetry.lineCurrentAmps,
            powerWatts: currentTelemetry.powerWatts, controllerTempC: currentTelemetry.controllerTempC,
            controllerFaultFlags: currentTelemetry.controllerFaultFlags, controllerGear: currentTelemetry.controllerGear,
            batteryPercent: currentTelemetry.batteryPercent, batteryVoltageVolts: currentTelemetry.batteryVoltageVolts,
            estimatedRangeKm: currentTelemetry.estimatedRangeKm, vehicleMainPowerOn: currentTelemetry.mainPowerOn,
            vehicleStatusRaw: currentTelemetry.vehicleStatusRaw, referenceSpeedKmh: currentTelemetry.speedKmh,
            powerEvidence: evidence, diagnostics: diag
        )
        let cb = stateLock.withLock { _onObservation }
        cb?(observation)
    }

    private func emitStandbyPowerObservationOnQueue(reason: String) {
        let now = ProcessInfo.processInfo.systemUptime
        let origin = TelemetryOrigin(domain: .vehicleHead, pluginID: pluginID, displayLabel: displayName)
        let observation = TelemetryObservation(
            origin: origin, observedUptime: now, timestamp: Date(),
            powerEvidence: PowerEvidence(origin: origin, state: .unknown, tier: .ineligible, observedUptime: now, reason: reason)
        )
        let cb = stateLock.withLock { _onObservation }
        cb?(observation)
    }

    private func publishConnectionStateOnQueue(_ state: BLELinkSessionState, authenticated: Bool, statusText: String) {
        lastPublishedState = state
        let cb: (@Sendable (BLELinkSessionState, String) -> Void)? = stateLock.withLock {
            _isConnected = state.isConnected
            _isAuthenticated = authenticated
            _statusText = statusText
            return _onConnectionStateChanged
        }
        cb?(state, statusText)
    }

    private func emitLogOnQueue(_ message: String) {
        let safe = logger?.redact(message) ?? message
        logger?.log(safe, category: "M365-BLE")
        let cb = stateLock.withLock { _onLog }
        cb?(safe)
    }

    private func teardownLinkOnQueue(userInitiated: Bool) {
        sessionEpoch &+= 1
        connectAttemptInFlight = false
        connectTask?.cancel(); connectTask = nil
        gattSettleWorkItem?.cancel(); gattSettleWorkItem = nil
        pollWorkItem?.cancel(); pollWorkItem = nil
        requestTimeoutWorkItem?.cancel(); requestTimeoutWorkItem = nil
        reconnectWorkItem?.cancel(); reconnectWorkItem = nil

        notifyReady = false
        receivedValidTelemetryFrame = false
        inFlightField = nil
        pollIndex = 0
        consecutiveTimeouts = 0
        fieldFailCounts.removeAll()
        fieldCooldownUntil.removeAll()
        assembler.reset()
        currentTelemetry.clearLiveReadings()

        if let s = linkSession {
            s.onStateChanged = nil; s.onCharacteristicsDiscovered = nil
            s.onValueReceived = nil; s.onWriteFailure = nil; s.onLog = nil
            if let activeBroker = broker { activeBroker.invalidateSession(s, for: .vehicleHead) }
            else { s.disconnect() }
        }
        linkSession = nil
        if let pid = leasedPeripheralID {
            broker?.releaseLease(peripheralID: pid, for: .vehicleHead)
            leasedPeripheralID = nil
        }
        let snapshot = currentTelemetry
        stateLock.withLock { _latestTelemetry = snapshot }
        if userInitiated {
            publishConnectionStateOnQueue(.idle, authenticated: false, statusText: "未连接")
        }
    }

    private func scheduleReconnectOnQueue(reason: String) {
        guard running else { return }
        teardownLinkOnQueue(userInitiated: false)
        let epoch = sessionEpoch
        reconnectAttempt = min(reconnectAttempt + 1, 6)
        let delay = min(8.0, 1.5 * pow(1.5, Double(reconnectAttempt - 1)))
        publishConnectionStateOnQueue(.reconnecting(reason: reason), authenticated: false, statusText: "重连中（\(reason)）")
        emitStandbyPowerObservationOnQueue(reason: "M365 BLE 重连中")

        let item = DispatchWorkItem { [weak self] in
            guard let self, self.running, self.sessionEpoch == epoch else { return }
            self.beginAutoConnectOnQueue()
        }
        reconnectWorkItem = item
        bleQueue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func currentConnectedNameOnQueue() -> String {
        if !cachedGattName.isEmpty { return cachedGattName }
        if !cachedScanName.isEmpty { return cachedScanName }
        return linkSession?.connectedPeripheralName ?? "M365"
    }

    // MARK: - Helpers

    private struct SlotBindingSubset: Decodable {
        var vehicleHeadPeripheralID: UUID?
        var vehicleHeadPeripheralName: String?
    }

    private static func resolveSlotBinding(profile: VehicleProfile, config: M365VehicleConfig) -> (id: UUID?, name: String?) {
        if let data = profile.pluginConfigs["app.slot_bindings"],
           let binding = try? JSONDecoder().decode(SlotBindingSubset.self, from: data),
           let slotID = binding.vehicleHeadPeripheralID {
            return (slotID, binding.vehicleHeadPeripheralName ?? config.boundPeripheralName)
        }
        return (config.boundPeripheralID, config.boundPeripheralName)
    }

    private static func containsExcludedNameKeyword(_ upper: String) -> Bool {
        if excludedKeywords.contains(where: { upper.contains($0) }) { return true }
        if upper == "NB" || upper.hasPrefix("NB") { return true }
        let tokens = upper.split { !$0.isLetter && !$0.isNumber }
        return tokens.contains { $0 == "NB" || $0.hasPrefix("NB") }
    }

    private static func normalizeUUID(_ raw: String) -> String {
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return upper.count == 4 ? "0000\(upper)-0000-1000-8000-00805F9B34FB" : upper
    }
}
