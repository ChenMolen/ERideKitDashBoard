import ERideDomain
import Foundation

/// Operational read-only Ninebot vehicle head plugin (`0x5B -> 0x5D` auth, `cmd=0x01` telemetry,
/// `0x23:0x71` TFT wake, `0x23:0x06 idx=0xF7` native overlay appearance sync).
/// Operates exclusively over `BLERadioBrokerProtocol` / `BLELinkSessionProtocol`.
public final class NinebotTelemetrySession: VehicleHeadPlugin,
    DisplayWakeCapability,
    NativeOverlayAppearanceCapability,
    FieldYieldSubscriber,
    @unchecked Sendable
{
    public static let pluginID = "vehicle.ninebot"

    public static let nordicServiceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let nordicWriteUUID = "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"
    public static let nordicNotifyUUID = "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"

    public static let ninebotServiceUUID = "6E400001-0000-0000-006E-696E65626F74"
    public static let ninebotWriteUUID = "6E400002-0000-0000-006E-696E65626F74"
    public static let ninebotNotifyUUID = "6E400004-0000-0000-006E-696E65626F74"

    public static let deviceNameUUID = "00002A00-0000-1000-8000-00805F9B34FB"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .vehicleHead,
        displayName: "九号车机 BLE",
        summary: "Enc2 只读车身/BMS/胎压遥测与仪表开屏联动",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: true
    )

    public let pluginID: String = NinebotTelemetrySession.pluginID
    public let displayName: String = "九号车机 BLE"

    // MARK: - Thread-Safe Public State & Callbacks

    private let stateLock = NSLock()
    private var _config: NinebotVehicleConfig
    private var _isConnected: Bool = false
    private var _isAuthenticated: Bool = false
    private var _statusText: String = "未连接"
    private var _displayWakeState: DisplayWakeState = .disabled
    private var _latestTelemetry = NinebotVehicleTelemetry()
    private var _activeChannel: NinebotNUSChannel = .nordic
    private var _availableChannels: [NinebotNUSChannel] = []
    private var _tftKeepaliveReplies: Int = 0

    private var _onObservation: (@Sendable (TelemetryObservation) -> Void)?
    private var _onConnectionStateChanged: (@Sendable (BLELinkSessionState, String) -> Void)?
    private var _onLog: (@Sendable (String) -> Void)?
    private var _onDisplayWakeStateChanged: (@Sendable (DisplayWakeState) -> Void)?
    private var _onVehicleExitedDisplay: (@Sendable () -> Void)?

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

    public var onDisplayWakeStateChanged: (@Sendable (DisplayWakeState) -> Void)? {
        get { stateLock.withLock { _onDisplayWakeStateChanged } }
        set { stateLock.withLock { _onDisplayWakeStateChanged = newValue } }
    }

    public var onVehicleExitedDisplay: (@Sendable () -> Void)? {
        get { stateLock.withLock { _onVehicleExitedDisplay } }
        set { stateLock.withLock { _onVehicleExitedDisplay = newValue } }
    }

    public var isConnected: Bool {
        stateLock.withLock { _isConnected }
    }

    public var isAuthenticated: Bool {
        stateLock.withLock { _isAuthenticated }
    }

    public var statusText: String {
        stateLock.withLock { _statusText }
    }

    public var isDisplayWakeEnabled: Bool {
        stateLock.withLock { _config.tftWakeEnabled }
    }

    public var displayWakeState: DisplayWakeState {
        stateLock.withLock { _displayWakeState }
    }

    public var latestTelemetry: NinebotVehicleTelemetry {
        stateLock.withLock { _latestTelemetry }
    }

    public var activeChannel: NinebotNUSChannel {
        stateLock.withLock { _activeChannel }
    }

    public var availableChannels: [NinebotNUSChannel] {
        stateLock.withLock { _availableChannels }
    }

    public var tftKeepaliveReplies: Int {
        stateLock.withLock { _tftKeepaliveReplies }
    }

    public var linkProfile: BLELinkProfile {
        BLELinkProfile(
            slotID: .vehicleHead,
            pluginID: pluginID,
            serviceUUIDs: [Self.nordicServiceUUID, Self.ninebotServiceUUID],
            excludedServiceUUIDs: [],
            excludedNameKeywords: [],
            notifyCharacteristicUUIDs: [Self.nordicNotifyUUID, Self.ninebotNotifyUUID],
            writeCharacteristicUUIDs: [Self.nordicWriteUUID, Self.ninebotWriteUUID],
            readCharacteristicUUIDs: [Self.deviceNameUUID],
            preSubscribeAuthWrite: nil,
            isAlwaysPowered: false,
            gattSettleDelaySeconds: 0.35,
            requiresUnfilteredForegroundScan: true,
            silentWriteFlipTimeoutSeconds: 2.5
        )
    }

    // MARK: - Serial Operational State (bleQueue only)

    private let bleQueue = DispatchQueue(label: "com.eridekit.ninebot.telemetry", qos: .userInitiated)
    private var running: Bool = false
    private var sessionEpoch: UInt64 = 0
    private var profile: VehicleProfile?
    private var config: NinebotVehicleConfig
    private var broker: (any BLERadioBrokerProtocol)?
    private var secretStore: (any SecretStoreProtocol)?
    private var logger: (any RideLoggerProtocol)?
    private var linkSession: (any BLELinkSessionProtocol)?
    private var leasedPeripheralID: UUID?

    private var activeCredential: NinebotCredential?
    private let cipher = NinebotEnc2Cipher()
    private let nordicAssembler = NinebotEnc2Assembler()
    private let ninebotAssembler = NinebotEnc2Assembler()
    private var cachedChannel: NinebotNUSChannel = .nordic
    private var cachedGattName: String = ""
    private var cachedScanName: String = ""
    private var discoveredChars: [String: [String]] = [:]

    private var currentTelemetry = NinebotVehicleTelemetry()
    private var lastKnownMainPowerOn: Bool?
    private var yieldedFields: Set<TelemetryField> = []

    private var authInProgress: Bool = false
    private var authCompleted: Bool = false
    private var authInbox: [(channel: NinebotNUSChannel, wire: Data)] = []

    private var gattSettleWorkItem: DispatchWorkItem?
    private var pollWorkItem: DispatchWorkItem?
    private var requestTimeoutWorkItem: DispatchWorkItem?
    private var reconnectWorkItem: DispatchWorkItem?
    private var tftRetryWorkItem: DispatchWorkItem?
    private var connectTask: Task<Void, Never>?
    private var handshakeTask: Task<Void, Never>?
    private var connectAttemptInFlight: Bool = false
    private var lastPublishedState: BLELinkSessionState = .idle

    private var inFlightField: NinebotRegisterField?
    private var pollIndex: Int = 0
    private var consecutiveTimeouts: Int = 0
    private var consecutiveMACErrors: Int = 0
    private var reconnectAttempt: Int = 0
    private var fieldFailCounts: [NinebotRegisterField: Int] = [:]
    private var fieldCooldownUntil: [NinebotRegisterField: TimeInterval] = [:]

    private var tftGuard = NinebotTFTSessionGuard()
    private var pendingTFTSentUptime: TimeInterval = 0
    private var tftKeepaliveCount: Int = 0
    private var loggedValidTPMS: Bool = false

    public init(config: NinebotVehicleConfig = NinebotVehicleConfig()) {
        self._config = config
        self.config = config
        self._displayWakeState = config.tftWakeEnabled ? .standby : .disabled
        self._activeChannel = config.preferredChannel ?? .nordic
        self.cachedChannel = config.preferredChannel ?? .nordic
    }

    deinit {
        connectTask?.cancel()
        handshakeTask?.cancel()
        gattSettleWorkItem?.cancel()
        pollWorkItem?.cancel()
        requestTimeoutWorkItem?.cancel()
        reconnectWorkItem?.cancel()
        tftRetryWorkItem?.cancel()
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
                if let activeBroker {
                    activeBroker.invalidateSession(session, for: .vehicleHead)
                } else {
                    session.disconnect()
                }
            }
            if let pid {
                activeBroker?.releaseLease(peripheralID: pid, for: .vehicleHead)
            }
        }
    }

    // MARK: - VehicleHeadPlugin

    public func matchConfidence(for peripheral: BLEDiscoveredPeripheral) -> Int {
        let cfg = stateLock.withLock { _config }
        if let bound = cfg.boundPeripheralID, bound == peripheral.id {
            return 100
        }
        if let mfr = peripheral.manufacturerData,
           NinebotAdvInfo.parse(mfr, rssi: peripheral.rssi) != nil {
            return 95
        }
        let services = Set(peripheral.advertisedServiceUUIDs.map(Self.normalizeUUID))
        if services.contains(Self.ninebotServiceUUID) {
            return 85
        }
        if services.contains(Self.nordicServiceUUID) {
            let upper = (peripheral.localName ?? peripheral.name).uppercased()
            if upper.contains("NINEBOT") || upper.contains("NB") || upper.contains("SEGWAY") || upper.contains("FZ") || upper.contains("MZ") {
                return 80
            }
            return 60
        }
        return 0
    }

    public func start(
        profile: VehicleProfile,
        broker: any BLERadioBrokerProtocol,
        secretStore: any SecretStoreProtocol,
        logger: any RideLoggerProtocol
    ) {
        let decodedConfig = NinebotVehicleConfig.decode(from: profile, pluginID: pluginID)
        stateLock.withLock {
            _config = decodedConfig
            if !decodedConfig.tftWakeEnabled {
                _displayWakeState = .disabled
            } else if case .disabled = _displayWakeState {
                _displayWakeState = .standby
            }
        }

        bleQueue.async { [weak self] in
            guard let self else { return }
            self.teardownLinkOnQueue(userInitiated: false)
            self.running = true
            self.sessionEpoch &+= 1
            self.profile = profile
            self.config = decodedConfig
            self.broker = broker
            self.secretStore = secretStore
            self.logger = logger
            self.reconnectAttempt = 0

            self.loadCredentialAndConfigureOnQueue(profile: profile, secretStore: secretStore, logger: logger)

            guard let cred = self.activeCredential, cred.isValid else {
                self.publishConnectionStateOnQueue(.idle, authenticated: false, statusText: "未配置有效凭证")
                return
            }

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
            self.broker = nil
            self.secretStore = nil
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
            guard let self else { return }
            guard self.running, self.linkSession == nil, self.activeCredential?.isValid == true else { return }
            self.reconnectWorkItem?.cancel()
            self.reconnectWorkItem = nil
            self.reconnectAttempt = 0
            self.beginAutoConnectOnQueue()
        }
    }

    public func nudgeReconnectIfNeeded() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            guard self.running,
                  self.config.autoConnect,
                  self.activeCredential?.isValid == true,
                  let broker = self.broker,
                  broker.bluetoothAvailable,
                  self.linkSession == nil else {
                return
            }
            let shouldWake: Bool
            if self.reconnectWorkItem != nil {
                shouldWake = true
            } else {
                switch self.lastPublishedState {
                case .bluetoothUnavailable, .reconnecting, .failed, .idle:
                    shouldWake = true
                case .scanning, .awaitingPowerOn, .connecting, .connected:
                    shouldWake = false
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
        let decodedConfig = NinebotVehicleConfig.decode(from: profile, pluginID: pluginID)
        stateLock.withLock {
            _config = decodedConfig
            if !decodedConfig.tftWakeEnabled {
                _displayWakeState = .disabled
            } else if case .disabled = _displayWakeState {
                _displayWakeState = .standby
            }
        }

        bleQueue.async { [weak self] in
            guard let self else { return }
            let previousMode = self.config.tftWakeEnabled
            let previousAutoConnect = self.config.autoConnect
            self.profile = profile
            self.config = decodedConfig
            if let ch = decodedConfig.preferredChannel {
                self.cachedChannel = ch
                self.stateLock.withLock { self._activeChannel = ch }
            }
            if !decodedConfig.tftWakeEnabled {
                self.tftRetryWorkItem?.cancel()
                self.tftRetryWorkItem = nil
                self.tftGuard.invalidate()
                self.publishDisplayWakeOnQueue(.disabled)
            } else if !previousMode {
                self.publishDisplayWakeOnQueue(.standby)
            }
            if let store = self.secretStore, let log = self.logger {
                self.loadCredentialAndConfigureOnQueue(profile: profile, secretStore: store, logger: log)
            }
            if previousAutoConnect && !decodedConfig.autoConnect {
                if !self.authCompleted && !self.isConnected {
                    self.broker?.stopScan(for: .vehicleHead)
                    self.teardownLinkOnQueue(userInitiated: false)
                    self.publishConnectionStateOnQueue(.idle, authenticated: false, statusText: "未连接")
                }
            } else if !previousAutoConnect && decodedConfig.autoConnect {
                if self.running, self.linkSession == nil, self.activeCredential?.isValid == true {
                    self.reconnectAttempt = 0
                    self.beginAutoConnectOnQueue()
                }
            }
        }
    }

    // MARK: - DisplayWakeCapability

    public func requestDisplayWake(modeID: String?, forceIfAuthenticated: Bool) {
        bleQueue.async { [weak self] in
            guard let self else { return }
            guard forceIfAuthenticated || self.config.tftWakeEnabled else {
                self.publishDisplayWakeOnQueue(.disabled)
                return
            }
            guard self.authCompleted else {
                self.publishDisplayWakeOnQueue(.failed("九号 BLE 尚未完成认证"))
                return
            }
            let mode = modeID.flatMap { NinebotTFTProjectionMode(rawValue: $0) } ?? self.config.tftProjectionMode
            let epoch = self.tftGuard.beginStart(mode: mode)
            self.tftRetryWorkItem?.cancel()
            self.tftRetryWorkItem = nil
            self.sendTFTStartAttemptOnQueue(mode: mode, epoch: epoch)
        }
    }

    public func requestDisplaySleep() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.tftRetryWorkItem?.cancel()
            self.tftRetryWorkItem = nil
            self.tftGuard.invalidate()
            if self.authCompleted {
                self.sendTFTCommandOnQueue(.stop)
            }
            self.publishDisplayWakeOnQueue(self.config.tftWakeEnabled ? .standby : .disabled)
        }
    }

    // MARK: - NativeOverlayAppearanceCapability

    public func setNativeOverlayLightAppearance(_ isLight: Bool) {
        bleQueue.async { [weak self] in
            guard let self else { return }
            guard self.authCompleted, self.config.nativeOverlaySyncEnabled else { return }
            let frame = NinebotNativeOverlayCommand.makeFrame(
                isLight: isLight,
                tftBoard: self.config.registerTable.tftBoard
            )
            self.sendOperationalFrameOnQueue(
                frame,
                permission: .whitelistedDisplayControl,
                logLabel: "原生浮层主题同步(\(isLight ? "浅色" : "深色"))"
            )
        }
    }

    // MARK: - FieldYieldSubscriber

    public func fieldOwnershipDidChange(_ ownership: FieldOwnershipMap) {
        bleQueue.async { [weak self] in
            guard let self else { return }
            var yielded = Set<TelemetryField>()
            if let speedOwner = ownership[.speed], speedOwner.domain == .controller {
                yielded.insert(.speed)
            }
            if let powerOwner = ownership[.power], powerOwner.domain == .controller {
                yielded.insert(.power)
            }
            self.yieldedFields = yielded
        }
    }

    // MARK: - Internal Connection & Auth Lifecycle

    private func loadCredentialAndConfigureOnQueue(
        profile: VehicleProfile,
        secretStore: any SecretStoreProtocol,
        logger: any RideLoggerProtocol
    ) {
        switch NinebotCredentialStorage.load(profileID: profile.id, pluginID: pluginID, secretStore: secretStore) {
        case .notConfigured:
            activeCredential = nil
            emitLogOnQueue("未检测到九号 Enc2 凭证，保持待命")
        case .corrupted(let reason):
            activeCredential = nil
            emitLogOnQueue("九号 Enc2 凭证损坏（\(reason)），已拒绝触发自动重配")
        case .loaded(let cred):
            activeCredential = cred
            registerCredentialSecrets(cred, logger: logger)
            if let ch = cred.nusChannel, config.preferredChannel == nil {
                cachedChannel = ch
                stateLock.withLock { _activeChannel = ch }
            }
            if let addr = cred.bleBoardAddr {
                config.registerTable.updatingBLEBoard(addr)
            }
        }
    }

    private func registerCredentialSecrets(_ cred: NinebotCredential, logger: any RideLoggerProtocol) {
        if !cred.pwdHex.isEmpty { logger.registerSecret(cred.pwdHex) }
        if !cred.snHex.isEmpty { logger.registerSecret(cred.snHex) }
        if !cred.authParamHex.isEmpty { logger.registerSecret(cred.authParamHex) }
    }

    private func beginAutoConnectOnQueue() {
        guard running, let broker, let cred = activeCredential else { return }
        guard broker.bluetoothAvailable else {
            publishConnectionStateOnQueue(
                .bluetoothUnavailable(broker.bluetoothStateDescription),
                authenticated: false,
                statusText: broker.bluetoothStateDescription
            )
            return
        }

        if let preferredID = config.boundPeripheralID ?? UUID(uuidString: cred.peripheralUUID) {
            connectOnQueue(deviceID: preferredID, mode: .awaitPowerOn())
            return
        }

        let connected = broker.retrieveSystemConnectedPeripherals(serviceUUIDs: linkProfile.serviceUUIDs)
        if let match = connected.first(where: { !cred.btName.isEmpty && $0.name == cred.btName }) ?? connected.first {
            connectOnQueue(deviceID: match.id, mode: .interactive())
            return
        }

        startAutoConnectScanOnQueue(checkCached: true)
    }

    private func startAutoConnectScanOnQueue(checkCached: Bool) {
        guard running, let broker else { return }
        broker.onDiscoveredPeripheralsChanged = { [weak self] peripherals in
            guard let self else { return }
            self.bleQueue.async { [weak self] in
                self?.handleDiscoveredPeripheralsOnQueue(peripherals)
            }
        }
        publishConnectionStateOnQueue(.scanning, authenticated: false, statusText: "扫描九号车辆…")
        broker.startScan(for: .vehicleHead, profile: linkProfile, allowDuplicates: false)
        if checkCached {
            handleDiscoveredPeripheralsOnQueue(broker.discoveredPeripherals)
        }
    }

    private func handleDiscoveredPeripheralsOnQueue(_ peripherals: [BLEDiscoveredPeripheral]) {
        guard running, linkSession == nil, let cred = activeCredential else { return }
        if let target = peripherals.first(where: { p in
            if let bound = config.boundPeripheralID, bound == p.id { return true }
            if !cred.peripheralUUID.isEmpty, p.id.uuidString == cred.peripheralUUID { return true }
            if !cred.btName.isEmpty, (p.localName == cred.btName || p.name == cred.btName) { return true }
            return false
        }) {
            reconnectWorkItem?.cancel()
            reconnectWorkItem = nil
            broker?.stopScan(for: .vehicleHead)
            connectOnQueue(deviceID: target.id, mode: .interactive())
        }
    }

    private func connectOnQueue(deviceID: UUID, mode: BLELinkConnectMode) {
        guard running, let broker else { return }
        teardownLinkOnQueue(userInitiated: false)

        guard broker.acquireLease(peripheralID: deviceID, for: .vehicleHead) else {
            publishConnectionStateOnQueue(
                .failed(reason: "九号车机蓝牙租约被其他硬件槽位占用"),
                authenticated: false,
                statusText: "蓝牙租约冲突"
            )
            return
        }
        leasedPeripheralID = deviceID
        broker.stopScan(for: .vehicleHead)

        let permission: BLELinkPermission = (config.tftWakeEnabled || config.nativeOverlaySyncEnabled)
            ? .whitelistedDisplayControl
            : .readOnlyTelemetry

        let session: any BLELinkSessionProtocol
        do {
            session = try broker.openSession(
                slot: .vehicleHead,
                profile: linkProfile,
                permission: permission,
                guardPolicy: NinebotCommandPolicy.telemetryOnly
            )
        } catch {
            broker.releaseLease(peripheralID: deviceID, for: .vehicleHead)
            leasedPeripheralID = nil
            publishConnectionStateOnQueue(.failed(reason: error.localizedDescription), authenticated: false, statusText: "打开会话失败")
            return
        }

        linkSession = session
        connectAttemptInFlight = true
        let epoch = sessionEpoch
        let displayHint = activeCredential?.btName.isEmpty == false ? (activeCredential?.btName ?? "Ninebot") : "Ninebot"
        cachedScanName = displayHint
        cachedGattName = ""
        switch mode {
        case .awaitPowerOn:
            publishConnectionStateOnQueue(
                .awaitingPowerOn(peripheralName: displayHint, peripheralID: deviceID),
                authenticated: false,
                statusText: "等待 \(displayHint) 通电…"
            )
        case .interactive:
            publishConnectionStateOnQueue(
                .connecting(peripheralName: displayHint, peripheralID: deviceID),
                authenticated: false,
                statusText: "正在连接 \(displayHint)…"
            )
        }

        session.onStateChanged = { [weak self] newState in
            guard let self else { return }
            self.bleQueue.async { [weak self] in
                self?.handleLinkStateChangedOnQueue(newState, epoch: epoch)
            }
        }
        session.onCharacteristicsDiscovered = { [weak self] chars in
            guard let self else { return }
            self.bleQueue.async { [weak self] in
                self?.handleCharacteristicsDiscoveredOnQueue(chars, epoch: epoch)
            }
        }
        session.onValueReceived = { [weak self] charUUID, data in
            guard let self else { return }
            self.bleQueue.async { [weak self] in
                self?.handleValueReceivedOnQueue(charUUID: charUUID, data: data, epoch: epoch)
            }
        }
        session.onWriteFailure = { [weak self] charUUID, message in
            guard let self else { return }
            self.bleQueue.async { [weak self] in
                guard let self, self.sessionEpoch == epoch else { return }
                self.emitLogOnQueue("BLE 写入失败 (\(charUUID))：\(message)")
            }
        }
        session.onLog = { [weak self] text in
            guard let self else { return }
            self.bleQueue.async { [weak self] in
                guard let self, self.sessionEpoch == epoch else { return }
                self.emitLogOnQueue(text)
            }
        }

        connectTask?.cancel()
        connectTask = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let canProceed: Bool = await withCheckedContinuation { cont in
                guard let self else {
                    cont.resume(returning: false)
                    return
                }
                self.bleQueue.async { [weak self] in
                    guard let self,
                          !Task.isCancelled,
                          self.running,
                          self.sessionEpoch == epoch,
                          self.linkSession === session else {
                        cont.resume(returning: false)
                        return
                    }
                    cont.resume(returning: true)
                }
            }
            guard canProceed, !Task.isCancelled else { return }
            do {
                try await session.connect(peripheralID: deviceID, mode: mode)
                guard let self else { return }
                self.bleQueue.async { [weak self] in
                    guard let self, self.running, self.sessionEpoch == epoch, self.linkSession === session else { return }
                    self.connectAttemptInFlight = false
                    let currentChars = session.discoveredCharacteristics
                    if !currentChars.isEmpty {
                        self.handleCharacteristicsDiscoveredOnQueue(currentChars, epoch: epoch)
                    }
                }
            } catch {
                guard let self else {
                    session.disconnect()
                    return
                }
                self.bleQueue.async { [weak self] in
                    guard let self, self.running, self.sessionEpoch == epoch, self.linkSession === session else {
                        session.disconnect()
                        return
                    }
                    self.connectAttemptInFlight = false
                    let kind = (error as? any BLELinkErrorClassifiable)?.bleLinkErrorKind
                    switch kind {
                    case .cancelled:
                        return
                    case .bluetoothUnavailable:
                        let detail = self.broker?.bluetoothStateDescription ?? error.localizedDescription
                        self.teardownLinkOnQueue(userInitiated: false)
                        self.publishConnectionStateOnQueue(
                            .bluetoothUnavailable(detail),
                            authenticated: false,
                            statusText: detail
                        )
                    case .peripheralNotFound:
                        if case .awaitPowerOn = mode {
                            self.emitLogOnQueue("系统蓝牙缓存未命中已绑定九号车机，切回低功耗扫描等待通电")
                            self.teardownLinkOnQueue(userInitiated: false)
                            self.startAutoConnectScanOnQueue(checkCached: false)
                        } else {
                            self.emitLogOnQueue("九号车机连接失败：\(error.localizedDescription)")
                            self.scheduleReconnectOnQueue(reason: error.localizedDescription)
                        }
                    default:
                        self.emitLogOnQueue("九号车机连接失败：\(error.localizedDescription)")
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
            if !authCompleted {
                publishConnectionStateOnQueue(state, authenticated: false, statusText: "已连 \(name)（待认证）")
            }
            let currentChars = linkSession?.discoveredCharacteristics ?? [:]
            if !currentChars.isEmpty {
                handleCharacteristicsDiscoveredOnQueue(currentChars, epoch: epoch)
            }
        case .failed(let reason):
            if connectAttemptInFlight {
                return
            }
            if authCompleted || running {
                scheduleReconnectOnQueue(reason: reason)
            }
        case .reconnecting(let reason):
            if !connectAttemptInFlight && (authCompleted || running) {
                scheduleReconnectOnQueue(reason: reason)
            }
        case .bluetoothUnavailable(let detail):
            connectAttemptInFlight = false
            teardownLinkOnQueue(userInitiated: false)
            publishConnectionStateOnQueue(state, authenticated: false, statusText: detail)
        case .idle:
            if !connectAttemptInFlight && running && authCompleted {
                scheduleReconnectOnQueue(reason: "连接断开")
            }
        default:
            publishConnectionStateOnQueue(state, authenticated: authCompleted, statusText: state.statusText)
        }
    }

    private func handleCharacteristicsDiscoveredOnQueue(_ chars: [String: [String]], epoch: UInt64) {
        guard sessionEpoch == epoch, let session = linkSession else { return }
        discoveredChars = chars
        let available = availableChannelsFromChars(chars)
        stateLock.withLock { _availableChannels = available }
        guard !available.isEmpty else { return }

        if let preferred = config.preferredChannel, available.contains(preferred) {
            cachedChannel = preferred
        } else if let credCh = activeCredential?.nusChannel, available.contains(credCh) {
            cachedChannel = credCh
        } else if !available.contains(cachedChannel), let first = available.first {
            cachedChannel = first
        }
        stateLock.withLock { _activeChannel = cachedChannel }

        session.setNotifyEnabled(true, characteristicUUID: cachedChannel.notifyCharacteristicUUID)
        if chars.values.joined().contains(where: { Self.normalizeUUID($0) == Self.deviceNameUUID }) {
            session.readValue(characteristicUUID: Self.deviceNameUUID)
        }

        guard !authInProgress && !authCompleted else { return }
        gattSettleWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self, self.sessionEpoch == epoch, !self.authInProgress, !self.authCompleted else { return }
            self.startOperationalHandshakeOnQueue(epoch: epoch)
        }
        gattSettleWorkItem = item
        bleQueue.asyncAfter(deadline: .now() + linkProfile.gattSettleDelaySeconds, execute: item)
    }

    private func startOperationalHandshakeOnQueue(epoch: UInt64) {
        guard running, sessionEpoch == epoch,
              let cred = activeCredential,
              let pwdData = NinebotHex.decode(cred.pwdHex), pwdData.count == 16 else {
            return
        }
        authInProgress = true
        authInbox.removeAll()
        nordicAssembler.reset()
        ninebotAssembler.reset()
        cipher.reset()

        let key1String = !cachedGattName.isEmpty ? cachedGattName : cred.btName
        let key1Data: Data? = key1String.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? nil
            : Data(key1String.trimmingCharacters(in: .whitespacesAndNewlines).utf8.suffix(16))
        let channel = cachedChannel
        let board = config.bleBoardAddr

        let name = currentConnectedNameOnQueue()
        if let pid = leasedPeripheralID {
            publishConnectionStateOnQueue(.connected(peripheralName: name, peripheralID: pid), authenticated: false, statusText: "正在 Enc2 握手 \(name)…")
        }

        handshakeTask?.cancel()
        handshakeTask = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                try await self.performOperationalAuth(
                    epoch: epoch,
                    key1Data: key1Data,
                    pwd: pwdData,
                    board: board,
                    channel: channel
                )
            } catch {
                self.bleQueue.async {
                    guard self.sessionEpoch == epoch else { return }
                    self.authInProgress = false
                    self.emitLogOnQueue("Enc2 自动握手失败：\(error.localizedDescription)")
                    self.emitStandbyPowerObservationOnQueue(reason: "握手未完成（\(error.localizedDescription)）")
                    if self.running {
                        self.scheduleReconnectOnQueue(reason: "握手失败")
                    }
                }
            }
        }
    }

    private func performOperationalAuth(
        epoch: UInt64,
        key1Data: Data?,
        pwd: Data,
        board: UInt8,
        channel: NinebotNUSChannel
    ) async throws {
        // Step 1: 0x5B PRE_COMM
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            bleQueue.async { [weak self] in
                guard let self, self.sessionEpoch == epoch, let session = self.linkSession else {
                    cont.resume(throwing: NinebotEnc2Error.message("九号会话已关闭"))
                    return
                }
                self.cipher.reset()
                self.cipher.setKey(key1Data, nil)
                let frame5B = NinebotEnc2Frame(dst: board, cmd: 0x5B)
                do {
                    try self.writeValidatedFrameOnQueue(frame5B, session: session, channel: channel, permission: .readOnlyTelemetry)
                    self.emitLogOnQueue("TX 0x5B [\(channel.shortTag)] dst=\(NinebotHex.byte(board))")
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }

        let resp5B: (frame: NinebotEnc2Frame, channel: NinebotNUSChannel)
        if let first = try await receiveHandshakeFrame(epoch: epoch, expectedCmd: 0x5B, timeout: 2.8) {
            resp5B = first
        } else {
            // Retry 0x5B once if first attempt timed out
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                bleQueue.async { [weak self] in
                    guard let self, self.sessionEpoch == epoch, let session = self.linkSession else {
                        cont.resume(throwing: NinebotEnc2Error.message("九号会话已断开"))
                        return
                    }
                    do {
                        try self.writeValidatedFrameOnQueue(NinebotEnc2Frame(dst: board, cmd: 0x5B), session: session, channel: channel, permission: .readOnlyTelemetry)
                        self.emitLogOnQueue("TX 0x5B 重试 [\(channel.shortTag)]")
                        cont.resume()
                    } catch {
                        cont.resume(throwing: error)
                    }
                }
            }
            guard let second = try await receiveHandshakeFrame(epoch: epoch, expectedCmd: 0x5B, timeout: 4.5) else {
                throw NinebotEnc2Error.message("0x5B 握手回包超时")
            }
            resp5B = second
        }

        let payload5BBytes = Array(resp5B.frame.payload)
        guard payload5BBytes.count >= 17 else {
            throw NinebotEnc2Error.message("0x5B 回包长度不足 (\(payload5BBytes.count)B)")
        }

        let authParam = Data(payload5BBytes.prefix(16))
        let sn = Data(payload5BBytes.dropFirst(16))

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            bleQueue.async { [weak self] in
                guard let self, self.sessionEpoch == epoch else {
                    cont.resume(throwing: NinebotEnc2Error.message("九号会话已重置"))
                    return
                }
                do {
                    try self.cipher.setAuth(authParam)
                    self.cipher.startSerial()
                    self.logger?.registerSecret(NinebotHex.encode(authParam))
                    self.logger?.registerSecret(NinebotHex.encode(sn))
                    self.emitLogOnQueue("RX 0x5B [\(resp5B.channel.shortTag)] 握手响应已就绪 (\(sn.count)B)")
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }

        try? await Task.sleep(nanoseconds: 60_000_000)

        // Step 2: 0x5D AUTH (fixed loop without dead ternary on constant maxAttempts)
        let resp5D = try await sendAuth0x5DWithRetry(
            epoch: epoch,
            board: board,
            sn: sn,
            pwd: pwd,
            authParam: authParam,
            channel: resp5B.channel,
            logLabel: "AUTH 0x5D"
        )

        guard resp5D.frame.cmd == 0x5D && resp5D.frame.idx == 1 else {
            throw NinebotEnc2Error.message("Enc2 AUTH 被拒 (idx=\(resp5D.frame.idx))")
        }

        bleQueue.async { [weak self] in
            guard let self, self.sessionEpoch == epoch else { return }
            self.authInProgress = false
            self.authCompleted = true
            self.cachedChannel = resp5D.channel
            self.stateLock.withLock { self._activeChannel = resp5D.channel }
            self.consecutiveTimeouts = 0
            self.consecutiveMACErrors = 0
            self.fieldFailCounts.removeAll()
            self.fieldCooldownUntil.removeAll()

            let name = self.currentConnectedNameOnQueue()
            if let pid = self.leasedPeripheralID {
                self.publishConnectionStateOnQueue(
                    .connected(peripheralName: name, peripheralID: pid),
                    authenticated: true,
                    statusText: "已认证 \(name)"
                )
            }
            self.publishDisplayWakeOnQueue(self.config.tftWakeEnabled ? .standby : .disabled)
            self.emitLogOnQueue("Enc2 认证成功 [\(resp5D.channel.shortTag)]，进入只读遥测轮询")
            self.emitStandbyPowerObservationOnQueue(reason: "九号 BLE 已认证，等待读取 VCU 主电状态")
            self.scheduleNextPollOnQueue(delay: 0.35, epoch: epoch)
        }
    }

    private func sendAuth0x5DWithRetry(
        epoch: UInt64,
        board: UInt8,
        sn: Data,
        pwd: Data,
        authParam: Data,
        channel: NinebotNUSChannel,
        logLabel: String
    ) async throws -> (frame: NinebotEnc2Frame, channel: NinebotNUSChannel) {
        let maxAttempts = 3
        for attempt in 1...maxAttempts {
            let label = "\(logLabel) (#\(attempt)/\(maxAttempts))"
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                bleQueue.async { [weak self] in
                    guard let self, self.sessionEpoch == epoch, let session = self.linkSession else {
                        cont.resume(throwing: NinebotEnc2Error.message("九号会话已断开"))
                        return
                    }
                    self.cipher.setKey(pwd, authParam)
                    let frame = NinebotEnc2Frame(dst: board, cmd: 0x5D, idx: 0, payload: sn)
                    do {
                        let serial = try self.writeValidatedFrameOnQueue(frame, session: session, channel: channel, permission: .readOnlyTelemetry)
                        self.emitLogOnQueue("TX \(label) [\(channel.shortTag)] ctr=\(serial)")
                        cont.resume()
                    } catch {
                        cont.resume(throwing: error)
                    }
                }
            }
            if let resp = try await receiveHandshakeFrame(epoch: epoch, expectedCmd: 0x5D, timeout: 3.0) {
                return resp
            }
        }
        throw NinebotEnc2Error.message("等待 0x5D 认证回包超时（已重试 \(maxAttempts) 次）")
    }

    private func receiveHandshakeFrame(
        epoch: UInt64,
        expectedCmd: UInt8,
        timeout: TimeInterval
    ) async throws -> (frame: NinebotEnc2Frame, channel: NinebotNUSChannel)? {
        let deadline = Date().addingTimeInterval(timeout)
        var decryptErrors = 0

        enum PopOutcome: Sendable {
            case empty
            case matched(NinebotEnc2Frame, NinebotNUSChannel)
            case skipped
            case decryptFailed(Error)
            case fatal(Error)
        }

        while Date() < deadline {
            let outcome: PopOutcome = await withCheckedContinuation { cont in
                bleQueue.async { [weak self] in
                    guard let self, self.sessionEpoch == epoch else {
                        cont.resume(returning: .fatal(NinebotEnc2Error.message("九号会话已失效")))
                        return
                    }
                    guard !self.authInbox.isEmpty else {
                        cont.resume(returning: .empty)
                        return
                    }
                    let item = self.authInbox.removeFirst()
                    do {
                        let (plain, _) = try self.cipher.decrypt(item.wire)
                        let frame = try NinebotEnc2Frame.decode(plain)
                        if frame.cmd != expectedCmd {
                            cont.resume(returning: .skipped)
                            return
                        }
                        cont.resume(returning: .matched(frame, item.channel))
                    } catch {
                        cont.resume(returning: .decryptFailed(error))
                    }
                }
            }

            switch outcome {
            case .matched(let frame, let ch):
                return (frame, ch)
            case .fatal(let err):
                throw err
            case .decryptFailed(let err):
                decryptErrors += 1
                if decryptErrors >= 8 {
                    throw err
                }
            case .skipped:
                continue
            case .empty:
                let remaining = deadline.timeIntervalSinceNow
                guard remaining.isFinite, remaining > 0 else { break }
                try await Task.sleep(nanoseconds: UInt64(min(remaining, 0.025) * 1_000_000_000))
            }
        }
        return nil
    }

    // MARK: - Operational Read-Only Polling & RX Decoding

    private func handleValueReceivedOnQueue(charUUID: String, data: Data, epoch: UInt64) {
        guard sessionEpoch == epoch, !data.isEmpty else { return }
        let norm = Self.normalizeUUID(charUUID)

        if norm == Self.deviceNameUUID {
            if let name = String(data: data, encoding: .utf8), !name.isEmpty {
                cachedGattName = name
            }
            return
        }

        let channel: NinebotNUSChannel
        let assembler: NinebotEnc2Assembler
        if norm == Self.nordicNotifyUUID {
            channel = .nordic
            assembler = nordicAssembler
        } else if norm == Self.ninebotNotifyUUID {
            channel = .ninebot
            assembler = ninebotAssembler
        } else {
            return
        }

        for wire in assembler.feed(data) {
            if authInProgress {
                authInbox.append((channel: channel, wire: wire))
            } else if authCompleted {
                handleOperationalWireOnQueue(wire, epoch: epoch)
            }
        }
    }

    private func handleOperationalWireOnQueue(_ wire: Data, epoch: UInt64) {
        guard sessionEpoch == epoch else { return }
        let plain: Data
        let serial: UInt32
        do {
            let decrypted = try cipher.decrypt(wire)
            plain = decrypted.plain
            serial = decrypted.serial
            consecutiveMACErrors = 0
        } catch {
            consecutiveMACErrors += 1
            emitLogOnQueue("解密失败（\(consecutiveMACErrors)）：\(error.localizedDescription)")
            if consecutiveMACErrors >= 4 && running {
                scheduleReconnectOnQueue(reason: "MAC 校验失败")
            }
            return
        }

        guard let frame = try? NinebotEnc2Frame.decode(plain) else { return }
        if frame.cmd == 0x71 {
            handleTFTResponseFrameOnQueue(frame, serial: serial)
        } else if frame.cmd == 0x04 || frame.cmd == 0x01 {
            handleRegisterResponseOnQueue(frame, epoch: epoch)
        }
    }

    private func scheduleNextPollOnQueue(delay: TimeInterval, epoch: UInt64) {
        pollWorkItem?.cancel()
        guard running, sessionEpoch == epoch, authCompleted, !authInProgress else { return }
        let item = DispatchWorkItem { [weak self] in
            self?.sendNextRegisterPollOnQueue(epoch: epoch)
        }
        pollWorkItem = item
        bleQueue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func sendNextRegisterPollOnQueue(epoch: UInt64) {
        guard running, sessionEpoch == epoch, authCompleted, !authInProgress,
              inFlightField == nil, let session = linkSession else {
            return
        }

        let now = ProcessInfo.processInfo.systemUptime
        let allFields = NinebotRegisterField.allCases
        var chosen: NinebotRegisterField?
        for offset in 0..<allFields.count {
            let idx = (pollIndex + offset) % allFields.count
            let candidate = allFields[idx]
            if shouldYieldField(candidate) { continue }
            let spec = config.registerTable.spec(for: candidate)
            guard spec.enabled else { continue }
            if let until = fieldCooldownUntil[candidate], now < until { continue }
            chosen = candidate
            pollIndex = (idx + 1) % allFields.count
            break
        }

        guard let field = chosen else {
            scheduleNextPollOnQueue(delay: 1.5, epoch: epoch)
            return
        }

        let spec = config.registerTable.spec(for: field)
        let frame = spec.makeReadFrame()
        do {
            _ = try writeValidatedFrameOnQueue(frame, session: session, channel: cachedChannel, permission: .readOnlyTelemetry)
            inFlightField = field
            requestTimeoutWorkItem?.cancel()
            let timeoutItem = DispatchWorkItem { [weak self] in
                self?.handlePollTimeoutOnQueue(field: field, epoch: epoch)
            }
            requestTimeoutWorkItem = timeoutItem
            bleQueue.asyncAfter(deadline: .now() + 2.0, execute: timeoutItem)
        } catch {
            emitLogOnQueue("只读轮询发送异常：\(error.localizedDescription)")
            scheduleNextPollOnQueue(delay: 1.5, epoch: epoch)
        }
    }

    private func shouldYieldField(_ field: NinebotRegisterField) -> Bool {
        switch field {
        case .referenceSpeed:
            return yieldedFields.contains(.speed)
        case .power:
            return yieldedFields.contains(.power)
        default:
            return false
        }
    }

    private func handlePollTimeoutOnQueue(field: NinebotRegisterField, epoch: UInt64) {
        guard sessionEpoch == epoch, inFlightField == field else { return }
        inFlightField = nil
        currentTelemetry.failedReads += 1

        let fails = (fieldFailCounts[field] ?? 0) + 1
        fieldFailCounts[field] = fails

        if field == .tirePressure {
            let cooldown: TimeInterval = (fails == 1) ? 60.0 : 300.0
            fieldCooldownUntil[field] = ProcessInfo.processInfo.systemUptime + cooldown
        } else {
            consecutiveTimeouts += 1
            if fails >= 3 {
                let cooldown = min(60.0, 15.0 * Double(fails - 2))
                fieldCooldownUntil[field] = ProcessInfo.processInfo.systemUptime + cooldown
            }
        }

        stateLock.withLock { _latestTelemetry = currentTelemetry }

        if consecutiveTimeouts >= 12 {
            emitLogOnQueue("九号 BLE 连续超时过多，重连恢复会话")
            scheduleReconnectOnQueue(reason: "轮询超时")
            return
        }
        scheduleNextPollOnQueue(delay: nextPollIntervalDelay(), epoch: epoch)
    }

    private func handleRegisterResponseOnQueue(_ frame: NinebotEnc2Frame, epoch: UInt64) {
        let now = ProcessInfo.processInfo.systemUptime
        let outcome = currentTelemetry.applyRegisterReply(
            frame,
            table: config.registerTable,
            powerDecodingMode: config.powerDecodingMode,
            nowUptime: now,
            lastKnownMainPowerOn: &lastKnownMainPowerOn
        )
        guard let matchedField = outcome.matchedField else { return }

        consecutiveTimeouts = 0
        fieldFailCounts[matchedField] = 0

        if matchedField == .tirePressure {
            fieldCooldownUntil[.tirePressure] = now + 30.0
            if currentTelemetry.tirePressure.hasSamples && !loggedValidTPMS {
                loggedValidTPMS = true
                emitLogOnQueue("原厂胎压已接收有效样本：\(currentTelemetry.tirePressure.detailedSummary)")
            }
        }

        if matchedField == .mainPower, let (prev, isOn) = outcome.mainPowerTransition {
            emitLogOnQueue("检测到车辆主电切换：\(prev ? "上电" : "熄火") → \(isOn ? "上电" : "熄火")")
            if isOn && config.tftWakeEnabled && config.autoReprojectOnPowerOn {
                let wakeEpoch = tftGuard.beginStart(mode: config.tftProjectionMode)
                sendTFTStartAttemptOnQueue(mode: config.tftProjectionMode, epoch: wakeEpoch)
            }
        }

        if inFlightField == matchedField {
            inFlightField = nil
            requestTimeoutWorkItem?.cancel()
            requestTimeoutWorkItem = nil
            scheduleNextPollOnQueue(delay: nextPollIntervalDelay(), epoch: epoch)
        }

        stateLock.withLock { _latestTelemetry = currentTelemetry }
        emitTelemetryObservationOnQueue(uptime: now)
    }

    private func nextPollIntervalDelay() -> TimeInterval {
        (yieldedFields.contains(.speed) && yieldedFields.contains(.power)) ? 1.1 : 0.65
    }

    // MARK: - TFT Wake & Exit Handling

    private func sendTFTStartAttemptOnQueue(mode: NinebotTFTProjectionMode, epoch: UInt64) {
        guard authCompleted,
              let attempt = tftGuard.recordAttempt(epoch: epoch, mode: mode) else {
            return
        }
        pendingTFTSentUptime = ProcessInfo.processInfo.systemUptime
        publishDisplayWakeOnQueue(.waking(modeID: mode.rawValue))
        sendTFTCommandOnQueue(.start(mode))

        if attempt < 3 {
            let retry = DispatchWorkItem { [weak self] in
                guard let self, self.tftGuard.isValidStartEpoch(epoch, mode: mode) else { return }
                self.emitLogOnQueue("TFT 0x23:0x71 未收到 ACK，第 \(attempt + 1)/3 次重试…")
                self.sendTFTStartAttemptOnQueue(mode: mode, epoch: epoch)
            }
            tftRetryWorkItem = retry
            bleQueue.asyncAfter(deadline: .now() + 2.5, execute: retry)
        } else {
            let giveUp = DispatchWorkItem { [weak self] in
                guard let self, self.tftGuard.isValidStartEpoch(epoch, mode: mode) else { return }
                self.tftGuard.invalidate()
                self.publishDisplayWakeOnQueue(.failed("3 次唤醒均未收到 0x23 ACK"))
            }
            tftRetryWorkItem = giveUp
            bleQueue.asyncAfter(deadline: .now() + 3.0, execute: giveUp)
        }
    }

    private func sendTFTCommandOnQueue(_ command: NinebotTFTProjectionCommand) {
        let frame = command.makeFrame(tftBoard: config.registerTable.tftBoard)
        sendOperationalFrameOnQueue(frame, permission: .whitelistedDisplayControl, logLabel: "TFT 0x23:0x71 \(command.label)")
    }

    private func handleTFTResponseFrameOnQueue(_ frame: NinebotEnc2Frame, serial: UInt32) {
        switch frame.idx {
        case 0x00:
            guard let mode = tftGuard.consumeStartAck() else {
                emitLogOnQueue("忽略过期 TFT 0x71 ACK (ctr=\(serial))")
                return
            }
            let rttMs = pendingTFTSentUptime > 0 ? (ProcessInfo.processInfo.systemUptime - pendingTFTSentUptime) * 1000.0 : nil
            tftRetryWorkItem?.cancel()
            tftRetryWorkItem = nil
            publishDisplayWakeOnQueue(.active(modeID: mode.rawValue, rttMs: rttMs))

        case 0x30:
            tftKeepaliveCount += 1
            let count = tftKeepaliveCount
            stateLock.withLock { _tftKeepaliveReplies = count }
            sendTFTCommandOnQueue(.keepalive)

        case 0xFF:
            tftGuard.invalidate()
            tftRetryWorkItem?.cancel()
            tftRetryWorkItem = nil
            sendTFTCommandOnQueue(.ackExit)
            publishDisplayWakeOnQueue(.exitedByVehicle)
            let cb = stateLock.withLock { _onVehicleExitedDisplay }
            cb?()

        default:
            break
        }
    }

    // MARK: - Outbound Pre-Encryption Policy Validation & Writing

    @discardableResult
    private func writeValidatedFrameOnQueue(
        _ frame: NinebotEnc2Frame,
        session: any BLELinkSessionProtocol,
        channel: NinebotNUSChannel,
        permission: BLELinkPermission
    ) throws -> UInt32 {
        let plain = frame.encode()
        let policyResult = NinebotCommandPolicy.telemetryOnly.validateOutbound(plain, permission: permission)
        guard policyResult.isAllowed else {
            if case .rejected(let reason) = policyResult {
                throw NinebotEnc2Error.message("安全策略拦截出站指令：\(reason)")
            }
            throw NinebotEnc2Error.message("安全策略拦截出站指令")
        }
        let (wire, serial) = try cipher.encrypt(plain)
        try session.write(wire, auditFrame: plain, to: channel.writeCharacteristicUUID)
        return serial
    }

    private func sendOperationalFrameOnQueue(
        _ frame: NinebotEnc2Frame,
        permission: BLELinkPermission,
        logLabel: String
    ) {
        guard let session = linkSession else { return }
        do {
            let serial = try writeValidatedFrameOnQueue(frame, session: session, channel: cachedChannel, permission: permission)
            emitLogOnQueue("TX \(logLabel) [\(cachedChannel.shortTag)] ctr=\(serial)")
        } catch {
            emitLogOnQueue("发送 \(logLabel) 失败：\(error.localizedDescription)")
        }
    }

    // MARK: - Observation & State Publishing

    private func emitTelemetryObservationOnQueue(uptime: TimeInterval) {
        let origin = TelemetryOrigin(domain: .vehicleHead, pluginID: pluginID, displayLabel: displayName)
        let evidence: PowerEvidence
        if authCompleted, let mainPowerOn = currentTelemetry.mainPowerOn {
            evidence = PowerEvidence(
                origin: origin,
                state: mainPowerOn ? .on : .off,
                tier: .ignitionSwitched,
                observedUptime: uptime,
                reason: mainPowerOn ? "九号 VCU 主电已解锁上电" : "九号 VCU 主电处于熄火/锁车状态"
            )
        } else {
            evidence = PowerEvidence(
                origin: origin,
                state: .unknown,
                tier: .ineligible,
                observedUptime: uptime,
                reason: "九号 BLE 待机/未确认主电状态"
            )
        }

        let observation = TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            timestamp: Date(),
            powerWatts: currentTelemetry.powerWatts,
            batteryPercent: currentTelemetry.originalBatteryPercent,
            batteryVoltageVolts: currentTelemetry.vehicleVoltageV,
            estimatedRangeKm: currentTelemetry.bestRangeKm,
            tirePressure: currentTelemetry.tirePressure.hasSamples ? currentTelemetry.tirePressure : nil,
            vehicleMainPowerOn: currentTelemetry.mainPowerOn,
            vehicleStatusRaw: currentTelemetry.disStatusRaw,
            referenceSpeedKmh: currentTelemetry.referenceDashSpeedKmh,
            powerEvidence: evidence,
            diagnostics: [
                "ninebot.successfulReads": "\(currentTelemetry.successfulReads)",
                "ninebot.failedReads": "\(currentTelemetry.failedReads)"
            ]
        )
        let cb = stateLock.withLock { _onObservation }
        cb?(observation)
    }

    private func emitStandbyPowerObservationOnQueue(reason: String) {
        let now = ProcessInfo.processInfo.systemUptime
        let origin = TelemetryOrigin(domain: .vehicleHead, pluginID: pluginID, displayLabel: displayName)
        let observation = TelemetryObservation(
            origin: origin,
            observedUptime: now,
            timestamp: Date(),
            powerEvidence: PowerEvidence(
                origin: origin,
                state: .unknown,
                tier: .ineligible,
                observedUptime: now,
                reason: reason
            )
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

    private func publishDisplayWakeOnQueue(_ state: DisplayWakeState) {
        let cb: (@Sendable (DisplayWakeState) -> Void)? = stateLock.withLock {
            _displayWakeState = state
            return _onDisplayWakeStateChanged
        }
        cb?(state)
    }

    private func emitLogOnQueue(_ message: String) {
        let safe = logger?.redact(message) ?? message
        logger?.log(safe, category: "NB-BLE")
        let cb = stateLock.withLock { _onLog }
        cb?(safe)
    }

    private func teardownLinkOnQueue(userInitiated: Bool) {
        sessionEpoch &+= 1
        connectAttemptInFlight = false
        connectTask?.cancel()
        connectTask = nil
        handshakeTask?.cancel()
        handshakeTask = nil
        gattSettleWorkItem?.cancel()
        gattSettleWorkItem = nil
        pollWorkItem?.cancel()
        pollWorkItem = nil
        requestTimeoutWorkItem?.cancel()
        requestTimeoutWorkItem = nil
        reconnectWorkItem?.cancel()
        reconnectWorkItem = nil
        tftRetryWorkItem?.cancel()
        tftRetryWorkItem = nil
        tftGuard.invalidate()

        authInProgress = false
        authCompleted = false
        authInbox.removeAll()
        inFlightField = nil
        pollIndex = 0
        consecutiveTimeouts = 0
        consecutiveMACErrors = 0
        fieldFailCounts.removeAll()
        fieldCooldownUntil.removeAll()
        pendingTFTSentUptime = 0
        loggedValidTPMS = false
        discoveredChars.removeAll()
        nordicAssembler.reset()
        ninebotAssembler.reset()
        cipher.reset()

        lastKnownMainPowerOn = nil
        if userInitiated {
            currentTelemetry = NinebotVehicleTelemetry()
        } else {
            currentTelemetry.originalBatteryPercent = nil
            currentTelemetry.vehicleVoltageV = nil
            currentTelemetry.estimatedRangeKm = nil
            currentTelemetry.remainingRangeKm = nil
            currentTelemetry.disStatusRaw = nil
            currentTelemetry.mainPowerRaw = nil
            currentTelemetry.mainPowerOn = nil
            currentTelemetry.powerWatts = nil
            currentTelemetry.tirePressure = TirePressureReading()
            currentTelemetry.referenceDashSpeedKmh = nil
            currentTelemetry.rawRegistersHex.removeAll()
            currentTelemetry.lastUpdatedUptime = 0
        }

        if let s = linkSession {
            s.onStateChanged = nil
            s.onCharacteristicsDiscovered = nil
            s.onValueReceived = nil
            s.onWriteFailure = nil
            s.onLog = nil
            if let activeBroker = broker {
                activeBroker.invalidateSession(s, for: .vehicleHead)
            } else {
                s.disconnect()
            }
        }
        linkSession = nil

        if let pid = leasedPeripheralID {
            broker?.releaseLease(peripheralID: pid, for: .vehicleHead)
            leasedPeripheralID = nil
        }

        let telemetrySnapshot = currentTelemetry
        stateLock.withLock {
            _availableChannels = []
            _latestTelemetry = telemetrySnapshot
        }
        if userInitiated {
            publishConnectionStateOnQueue(.idle, authenticated: false, statusText: "未连接")
            publishDisplayWakeOnQueue(config.tftWakeEnabled ? .standby : .disabled)
        }
    }

    private func scheduleReconnectOnQueue(reason: String) {
        guard running else { return }
        teardownLinkOnQueue(userInitiated: false)
        let epoch = sessionEpoch
        reconnectAttempt = min(reconnectAttempt + 1, 6)
        let delay = min(8.0, 1.5 * pow(1.5, Double(reconnectAttempt - 1)))
        publishConnectionStateOnQueue(.reconnecting(reason: reason), authenticated: false, statusText: "重连中（\(reason)）")
        emitStandbyPowerObservationOnQueue(reason: "九号 BLE 重连中")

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
        return linkSession?.connectedPeripheralName ?? "Ninebot"
    }

    private func availableChannelsFromChars(_ chars: [String: [String]]) -> [NinebotNUSChannel] {
        let allChars = Set(chars.values.joined().map(Self.normalizeUUID))
        var channels: [NinebotNUSChannel] = []
        if allChars.contains(Self.nordicWriteUUID) && allChars.contains(Self.nordicNotifyUUID) {
            channels.append(.nordic)
        }
        if allChars.contains(Self.ninebotWriteUUID) && allChars.contains(Self.ninebotNotifyUUID) {
            channels.append(.ninebot)
        }
        return channels
    }

    private static func normalizeUUID(_ raw: String) -> String {
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if upper.count == 4 {
            return "0000\(upper)-0000-1000-8000-00805F9B34FB"
        }
        return upper
    }
}
