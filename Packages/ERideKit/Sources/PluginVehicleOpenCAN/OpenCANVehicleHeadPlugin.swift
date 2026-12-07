import ERideDomain
import Foundation

/// Slot 1 (`VehicleHeadPlugin`) adapter for read-only OpenCAN-over-BLE / ESP32 CAN bridges
/// (SLCAN ASCII and GVRET binary) using a dedicated custom 128-bit service/notify UUID and
/// `DenyAllCommandGuardPolicy`.
public final class OpenCANVehicleHeadPlugin: VehicleHeadPlugin, @unchecked Sendable {
    public static let pluginID = "vehicle.open_can"
    public static let defaultServiceUUID = OpenCANVehicleConfig.defaultServiceUUID
    public static let defaultNotifyUUID = OpenCANVehicleConfig.defaultNotifyUUID
    public static let deviceNameUUID = "00002A00-0000-1000-8000-00805F9B34FB"

    public static let excludedServiceUUIDs: [String] = [
        "FFE0", "0000FFE0-0000-1000-8000-00805F9B34FB",
        "FFF0", "0000FFF0-0000-1000-8000-00805F9B34FB",
        "FF00", "0000FF00-0000-1000-8000-00805F9B34FB",
        "6E400001-B5A3-F393-E0A9-E50E24DCCA9E",
        "6E400001-0000-0000-006E-696E65626F74"
    ]
    private static let excludedNormalizedServiceUUIDs: Set<String> = [
        "0000FFE0-0000-1000-8000-00805F9B34FB",
        "0000FFF0-0000-1000-8000-00805F9B34FB",
        "0000FF00-0000-1000-8000-00805F9B34FB"
    ]
    public static let excludedNameKeywords: [String] = [
        "NINEBOT", "NB-", "NB_", "SEGWAY", "MISCOOTER", "M365",
        "FARD", "LINGBO", "LBMC", "JK-", "JIKONG", "ANT-", "DALY", "DL-", "JBD"
    ]
    private static let openCANNameTokens: [String] = [
        "OPENCAN", "ESP32-CAN", "ESP32CAN", "CAN-BLE", "CANBLE", "SLCAN", "GVRET"
    ]

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .vehicleHead,
        displayName: "OpenCAN 通用总线桥接",
        summary: "SLCAN ASCII / GVRET 二进制只读 CAN 桥接（无写入）",
        supportsBLEScanning: true,
        supportsDedicatedSettingsSheet: false
    )

    public let pluginID: String = OpenCANVehicleHeadPlugin.pluginID
    public let displayName: String = "OpenCAN 通用总线桥接"
    public let commandGuard: any CommandGuardPolicy = DenyAllCommandGuardPolicy(
        policyID: "guard.vehicle.open_can",
        reason: "OpenCAN bridge is strictly read-only telemetry; outbound CAN/BLE writes are disabled"
    )

    // MARK: - Thread-Safe Public State & Callbacks

    private let stateLock = NSLock()
    private var _config: OpenCANVehicleConfig
    private var _effectiveBoundPeripheralID: UUID?
    private var _effectiveBoundPeripheralName: String?
    private var _isConnected = false
    private var _isAuthenticated = false
    private var _statusText = "未连接"
    private var _latestTelemetry = OpenCANTelemetryState()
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
    public var latestTelemetry: OpenCANTelemetryState { stateLock.withLock { _latestTelemetry } }

    public var linkProfile: BLELinkProfile {
        let cfg = stateLock.withLock { _config }
        return BLELinkProfile(
            slotID: .vehicleHead,
            pluginID: pluginID,
            serviceUUIDs: [cfg.effectiveServiceUUID],
            excludedServiceUUIDs: Self.excludedServiceUUIDs,
            excludedNameKeywords: Self.excludedNameKeywords,
            notifyCharacteristicUUIDs: [cfg.effectiveNotifyUUID],
            writeCharacteristicUUIDs: [],
            readCharacteristicUUIDs: [Self.deviceNameUUID],
            preSubscribeAuthWrite: nil,
            isAlwaysPowered: false,
            gattSettleDelaySeconds: 0.1,
            requiresUnfilteredForegroundScan: true
        )
    }

    // MARK: - Serial Operational State (bleQueue only)

    private let bleQueue = DispatchQueue(label: "com.eridekit.opencan.vehicle", qos: .userInitiated)
    private var running = false
    private var sessionEpoch: UInt64 = 0
    private var profile: VehicleProfile?
    private var config: OpenCANVehicleConfig
    private var boundPeripheralID: UUID?
    private var boundPeripheralName: String?
    private var broker: (any BLERadioBrokerProtocol)?
    private var logger: (any RideLoggerProtocol)?
    private var linkSession: (any BLELinkSessionProtocol)?
    private var leasedPeripheralID: UUID?

    private let assembler: OpenCANFrameAssembler
    private var currentTelemetry = OpenCANTelemetryState()
    private var cachedScanName = ""
    private var cachedGattName = ""
    private var notifyReady = false
    private var receivedValidCANFrame = false
    private var connectAttemptInFlight = false
    private var lastPublishedState: BLELinkSessionState = .idle
    private var reconnectAttempt = 0
    private var reconnectWorkItem: DispatchWorkItem?
    private var connectTask: Task<Void, Never>?

    public init(config: OpenCANVehicleConfig = OpenCANVehicleConfig()) {
        self._config = config
        self.config = config
        self._effectiveBoundPeripheralID = config.boundPeripheralID
        self._effectiveBoundPeripheralName = config.boundPeripheralName
        self.boundPeripheralID = config.boundPeripheralID
        self.boundPeripheralName = config.boundPeripheralName
        self.assembler = OpenCANFrameAssembler(frameProtocol: config.frameProtocol, gvretLayout: config.gvretLayout)
    }

    deinit {
        connectTask?.cancel()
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
        if services.contains(where: Self.isExcludedNormalizedService) { return 0 }

        let candidateNames = [peripheral.localName ?? "", peripheral.name]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() }
            .filter { !$0.isEmpty }
        if candidateNames.contains(where: Self.containsExcludedNameKeyword) { return 0 }

        let (boundID, targetServiceUUID) = stateLock.withLock {
            (_effectiveBoundPeripheralID, _config.effectiveServiceUUID)
        }
        if let boundID, boundID == peripheral.id { return 100 }
        guard services.contains(targetServiceUUID) else { return 0 }
        let hasToken = candidateNames.contains { upper in Self.openCANNameTokens.contains { upper.contains($0) } }
        return hasToken ? 95 : 90
    }

    public func start(
        profile: VehicleProfile,
        broker: any BLERadioBrokerProtocol,
        secretStore: any SecretStoreProtocol,
        logger: any RideLoggerProtocol
    ) {
        _ = secretStore
        let decodedConfig = OpenCANVehicleConfig.decode(from: profile, pluginID: pluginID)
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
            self.assembler.configure(frameProtocol: decodedConfig.frameProtocol, gvretLayout: decodedConfig.gvretLayout)
            self.broker = broker
            self.logger = logger
            self.reconnectAttempt = 0
            if decodedConfig.autoConnect { self.beginAutoConnectOnQueue() }
            else { self.publishConnectionStateOnQueue(.idle, authenticated: false, statusText: "未连接") }
        }
    }

    public func stop() {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.running = false
            self.sessionEpoch &+= 1
            self.broker?.stopScan(for: .vehicleHead)
            self.teardownLinkOnQueue(userInitiated: true)
            self.emitStandbyPowerObservationOnQueue(reason: "OpenCAN 总线桥接已停止")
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
            if self.reconnectWorkItem != nil { shouldWake = true }
            else {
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
        let decodedConfig = OpenCANVehicleConfig.decode(from: profile, pluginID: pluginID)
        let binding = Self.resolveSlotBinding(profile: profile, config: decodedConfig)
        stateLock.withLock {
            _config = decodedConfig
            _effectiveBoundPeripheralID = binding.id
            _effectiveBoundPeripheralName = binding.name
        }
        bleQueue.async { [weak self] in
            guard let self else { return }
            let previousAutoConnect = self.config.autoConnect
            let uuidsChanged = self.config.effectiveServiceUUID != decodedConfig.effectiveServiceUUID
                || self.config.effectiveNotifyUUID != decodedConfig.effectiveNotifyUUID
            self.profile = profile
            self.config = decodedConfig
            self.boundPeripheralID = binding.id
            self.boundPeripheralName = binding.name
            self.assembler.configure(frameProtocol: decodedConfig.frameProtocol, gvretLayout: decodedConfig.gvretLayout)

            if previousAutoConnect && !decodedConfig.autoConnect {
                if !self.receivedValidCANFrame && !self.isConnected {
                    self.broker?.stopScan(for: .vehicleHead)
                    self.teardownLinkOnQueue(userInitiated: false)
                    self.publishConnectionStateOnQueue(.idle, authenticated: false, statusText: "未连接")
                }
            } else if uuidsChanged && self.running {
                self.teardownLinkOnQueue(userInitiated: false)
                if decodedConfig.autoConnect { self.reconnectAttempt = 0; self.beginAutoConnectOnQueue() }
                else { self.publishConnectionStateOnQueue(.idle, authenticated: false, statusText: "未连接") }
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
        if let best = connected.map({ ($0, matchConfidence(for: $0)) }).filter({ $0.1 >= 90 }).max(by: { $0.1 < $1.1 })?.0 {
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
        publishConnectionStateOnQueue(.scanning, authenticated: false, statusText: "扫描 OpenCAN 桥接器…")
        broker.startScan(for: .vehicleHead, profile: linkProfile, allowDuplicates: false)
        if checkCached { handleDiscoveredPeripheralsOnQueue(broker.discoveredPeripherals) }
    }

    private func handleDiscoveredPeripheralsOnQueue(_ peripherals: [BLEDiscoveredPeripheral]) {
        guard running, linkSession == nil else { return }
        guard let target = peripherals.map({ ($0, matchConfidence(for: $0)) }).filter({ $0.1 >= 90 }).max(by: { $0.1 < $1.1 })?.0 else { return }
        reconnectWorkItem?.cancel(); reconnectWorkItem = nil
        broker?.stopScan(for: .vehicleHead)
        connectOnQueue(deviceID: target.id, mode: .interactive())
    }

    private func connectOnQueue(deviceID: UUID, mode: BLELinkConnectMode) {
        guard running, let broker else { return }
        teardownLinkOnQueue(userInitiated: false)
        guard broker.acquireLease(peripheralID: deviceID, for: .vehicleHead) else {
            publishConnectionStateOnQueue(.failed(reason: "OpenCAN 蓝牙租约被其他槽位占用"), authenticated: false, statusText: "蓝牙租约冲突")
            return
        }
        leasedPeripheralID = deviceID
        broker.stopScan(for: .vehicleHead)

        let session: any BLELinkSessionProtocol
        do {
            session = try broker.openSession(slot: .vehicleHead, profile: linkProfile, permission: .readOnlyTelemetry, guardPolicy: commandGuard)
        } catch {
            broker.releaseLease(peripheralID: deviceID, for: .vehicleHead)
            leasedPeripheralID = nil
            publishConnectionStateOnQueue(.failed(reason: error.localizedDescription), authenticated: false, statusText: "打开会话失败")
            return
        }

        linkSession = session
        connectAttemptInFlight = true
        let epoch = sessionEpoch
        let displayHint = (boundPeripheralName?.isEmpty == false ? boundPeripheralName : nil) ?? "OpenCAN"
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
                self.emitLogOnQueue("OpenCAN BLE 写入被策略拒绝 (\(charUUID))：\(message)")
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
                    case .cancelled: return
                    case .bluetoothUnavailable:
                        let detail = self.broker?.bluetoothStateDescription ?? error.localizedDescription
                        self.teardownLinkOnQueue(userInitiated: false)
                        self.publishConnectionStateOnQueue(.bluetoothUnavailable(detail), authenticated: false, statusText: detail)
                    case .peripheralNotFound:
                        if case .awaitPowerOn = mode {
                            self.emitLogOnQueue("系统蓝牙缓存未命中已绑定 OpenCAN，切回扫描等待通电")
                            self.teardownLinkOnQueue(userInitiated: false)
                            self.startAutoConnectScanOnQueue(checkCached: false)
                        } else {
                            self.emitLogOnQueue("OpenCAN 连接失败：\(error.localizedDescription)")
                            self.scheduleReconnectOnQueue(reason: error.localizedDescription)
                        }
                    default:
                        self.emitLogOnQueue("OpenCAN 连接失败：\(error.localizedDescription)")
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
            connectAttemptInFlight = false; cachedScanName = name; reconnectAttempt = 0
            publishConnectionStateOnQueue(state, authenticated: receivedValidCANFrame, statusText: receivedValidCANFrame ? "已连接 \(name)" : "已连 \(name)（等待 CAN 帧）")
            let currentChars = linkSession?.discoveredCharacteristics ?? [:]
            if !currentChars.isEmpty { handleCharacteristicsDiscoveredOnQueue(currentChars, epoch: epoch) }
        case .failed(let reason), .reconnecting(let reason):
            if !connectAttemptInFlight && running { scheduleReconnectOnQueue(reason: reason) }
        case .bluetoothUnavailable(let detail):
            connectAttemptInFlight = false
            teardownLinkOnQueue(userInitiated: false)
            publishConnectionStateOnQueue(state, authenticated: false, statusText: detail)
        case .idle:
            if !connectAttemptInFlight && running && (notifyReady || receivedValidCANFrame) {
                scheduleReconnectOnQueue(reason: "连接断开")
            }
        default:
            publishConnectionStateOnQueue(state, authenticated: receivedValidCANFrame, statusText: state.statusText)
        }
    }

    private func handleCharacteristicsDiscoveredOnQueue(_ chars: [String: [String]], epoch: UInt64) {
        guard sessionEpoch == epoch, let session = linkSession else { return }
        let notifyUUID = config.effectiveNotifyUUID
        let allChars = Set(chars.values.joined().map(Self.normalizeUUID))
        guard allChars.contains(notifyUUID), !notifyReady else { return }
        notifyReady = true
        session.setNotifyEnabled(true, characteristicUUID: notifyUUID)
        if allChars.contains(Self.deviceNameUUID) { session.readValue(characteristicUUID: Self.deviceNameUUID) }
        assembler.reset()
    }

    private func handleValueReceivedOnQueue(charUUID: String, data: Data, epoch: UInt64) {
        guard sessionEpoch == epoch, !data.isEmpty else { return }
        let norm = Self.normalizeUUID(charUUID)
        if norm == Self.deviceNameUUID {
            if let name = String(data: data, encoding: .utf8), !name.isEmpty { cachedGattName = name }
            return
        }
        guard norm == config.effectiveNotifyUUID else { return }
        let frames = assembler.feed(data)
        guard !frames.isEmpty else { return }

        let now = ProcessInfo.processInfo.systemUptime
        var decodedAny = false
        for frame in frames {
            if currentTelemetry.applyFrame(frame, preset: config.dbcPreset, signalMap: config.signalMap, defaultBigEndian: config.bigEndianSignals, nowUptime: now) {
                decodedAny = true
            }
        }
        if notifyReady && !receivedValidCANFrame {
            receivedValidCANFrame = true
            let name = currentConnectedNameOnQueue()
            if let pid = leasedPeripheralID {
                publishConnectionStateOnQueue(.connected(peripheralName: name, peripheralID: pid), authenticated: true, statusText: "已连接 \(name)")
            } else {
                stateLock.withLock { _isAuthenticated = true }
            }
        }
        let snapshot = currentTelemetry
        stateLock.withLock { _latestTelemetry = snapshot }
        if decodedAny { emitTelemetryObservationOnQueue(uptime: now) }
    }

    // MARK: - Observation & State Publishing

    private func emitTelemetryObservationOnQueue(uptime: TimeInterval) {
        let origin = TelemetryOrigin(domain: .vehicleHead, pluginID: pluginID, displayLabel: displayName)
        let evidence: PowerEvidence
        if receivedValidCANFrame, let mainPowerOn = currentTelemetry.mainPowerOn {
            evidence = PowerEvidence(origin: origin, state: mainPowerOn ? .on : .off, tier: .ignitionSwitched, observedUptime: uptime, reason: mainPowerOn ? "OpenCAN 点火信号开启" : "OpenCAN 点火信号关闭")
        } else {
            evidence = PowerEvidence(origin: origin, state: .unknown, tier: .ineligible, observedUptime: uptime, reason: "等待 OpenCAN 点火状态帧确认通电")
        }
        var diag: [String: String] = [
            "opencan.validFrames": "\(currentTelemetry.validFramesReceived)",
            "opencan.framesDecoded": "\(currentTelemetry.framesDecoded)",
            "opencan.baudKbps": "\(config.canBaudKbps)",
            "opencan.dbcPreset": config.dbcPreset.rawValue
        ]
        if let proto = currentTelemetry.lastFrameProtocol { diag["opencan.protocol"] = proto.rawValue }

        let observation = TelemetryObservation(
            origin: origin, observedUptime: uptime, timestamp: Date(),
            speedKmh: currentTelemetry.speedKmh, motorRPM: currentTelemetry.motorRPM,
            lineCurrentAmps: currentTelemetry.lineCurrentAmps, powerWatts: currentTelemetry.powerWatts,
            controllerTempC: currentTelemetry.controllerTempC, motorTempC: currentTelemetry.motorTempC,
            controllerFaultFlags: currentTelemetry.controllerFaultFlags, controllerGear: currentTelemetry.controllerGear,
            batteryPercent: currentTelemetry.batteryPercent, batteryVoltageVolts: currentTelemetry.batteryVoltageVolts,
            estimatedRangeKm: currentTelemetry.estimatedRangeKm, tirePressure: currentTelemetry.tirePressure,
            vehicleMainPowerOn: currentTelemetry.mainPowerOn, vehicleStatusRaw: currentTelemetry.vehicleStatusRaw,
            referenceSpeedKmh: currentTelemetry.speedKmh, powerEvidence: evidence, diagnostics: diag
        )
        let cb = stateLock.withLock { _onObservation }
        cb?(observation)
    }

    private func emitStandbyPowerObservationOnQueue(reason: String) {
        let now = ProcessInfo.processInfo.systemUptime
        let origin = TelemetryOrigin(domain: .vehicleHead, pluginID: pluginID, displayLabel: displayName)
        let obs = TelemetryObservation(
            origin: origin, observedUptime: now, timestamp: Date(),
            powerEvidence: PowerEvidence(origin: origin, state: .unknown, tier: .ineligible, observedUptime: now, reason: reason)
        )
        let cb = stateLock.withLock { _onObservation }
        cb?(obs)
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
        logger?.log(safe, category: "OpenCAN-BLE")
        let cb = stateLock.withLock { _onLog }
        cb?(safe)
    }

    private func teardownLinkOnQueue(userInitiated: Bool) {
        sessionEpoch &+= 1; connectAttemptInFlight = false
        connectTask?.cancel(); connectTask = nil
        reconnectWorkItem?.cancel(); reconnectWorkItem = nil
        notifyReady = false; receivedValidCANFrame = false
        assembler.reset(); currentTelemetry.clearLiveReadings()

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
        if userInitiated { publishConnectionStateOnQueue(.idle, authenticated: false, statusText: "未连接") }
    }

    private func scheduleReconnectOnQueue(reason: String) {
        guard running else { return }
        teardownLinkOnQueue(userInitiated: false)
        let epoch = sessionEpoch
        reconnectAttempt = min(reconnectAttempt + 1, 6)
        let delay = min(8.0, 1.5 * pow(1.5, Double(reconnectAttempt - 1)))
        publishConnectionStateOnQueue(.reconnecting(reason: reason), authenticated: false, statusText: "重连中（\(reason)）")
        emitStandbyPowerObservationOnQueue(reason: "OpenCAN BLE 重连中")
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
        return linkSession?.connectedPeripheralName ?? "OpenCAN"
    }

    // MARK: - Helpers

    private struct SlotBindingSubset: Decodable {
        var vehicleHeadPeripheralID: UUID?
        var vehicleHeadPeripheralName: String?
    }

    private static func resolveSlotBinding(profile: VehicleProfile, config: OpenCANVehicleConfig) -> (id: UUID?, name: String?) {
        if let data = profile.pluginConfigs["app.slot_bindings"],
           let binding = try? JSONDecoder().decode(SlotBindingSubset.self, from: data),
           let slotID = binding.vehicleHeadPeripheralID {
            return (slotID, binding.vehicleHeadPeripheralName ?? config.boundPeripheralName)
        }
        return (config.boundPeripheralID, config.boundPeripheralName)
    }

    private static func containsExcludedNameKeyword(_ upper: String) -> Bool {
        if excludedNameKeywords.contains(where: { upper.contains($0) }) { return true }
        if upper == "NB" || upper.hasPrefix("NB") { return true }
        let tokens = upper.split { !$0.isLetter && !$0.isNumber }
        return tokens.contains { $0 == "NB" || $0.hasPrefix("NB") }
    }

    private static func isExcludedNormalizedService(_ norm: String) -> Bool {
        excludedNormalizedServiceUUIDs.contains(norm) || norm.hasPrefix("6E400001")
    }

    private static func normalizeUUID(_ raw: String) -> String {
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if upper.count == 4 { return "0000\(upper)-0000-1000-8000-00805F9B34FB" }
        if upper.count == 8 { return "\(upper)-0000-1000-8000-00805F9B34FB" }
        return upper
    }
}
