import Foundation
import ERideDomain
import ERideRadio
import PluginControllerLingbo
import PluginVehicleNinebot

// MARK: - Concurrency & Polling Utilities

/// Thread-safe value box for `@Sendable` closures in Swift 6 E2E tests.
public final class LockedBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T

    public init(_ initialValue: T) {
        self.storage = initialValue
    }

    public var value: T {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
        set {
            lock.lock()
            storage = newValue
            lock.unlock()
        }
    }

    public func get() -> T {
        value
    }

    public func set(_ newValue: T) {
        value = newValue
    }

    @discardableResult
    public func withValue<R>(_ body: (inout T) -> R) -> R {
        lock.lock()
        defer { lock.unlock() }
        return body(&storage)
    }
}

/// Non-flaky async polling helper for queue/background-task state convergence.
public enum AsyncPoller {
    @discardableResult
    public static func waitUntil(
        timeout: TimeInterval = 3.0,
        pollInterval: TimeInterval = 0.01,
        condition: @Sendable () -> Bool
    ) async -> Bool {
        if condition() {
            return true
        }
        let stepNanos = UInt64(max(0.001, pollInterval) * 1_000_000_000)
        let deadline = Date().addingTimeInterval(max(0, timeout))
        while Date() < deadline {
            if Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: stepNanos)
            if condition() {
                return true
            }
        }
        return condition()
    }

    @discardableResult
    public static func waitUntilAsync(
        timeout: TimeInterval = 3.0,
        pollInterval: TimeInterval = 0.01,
        condition: @Sendable () async -> Bool
    ) async -> Bool {
        if await condition() {
            return true
        }
        let stepNanos = UInt64(max(0.001, pollInterval) * 1_000_000_000)
        let deadline = Date().addingTimeInterval(max(0, timeout))
        while Date() < deadline {
            if Task.isCancelled { break }
            try? await Task.sleep(nanoseconds: stepNanos)
            if await condition() {
                return true
            }
        }
        return await condition()
    }
}

// MARK: - SmartBMS & Capability Mocks

/// Read-only command guard policy for `MockSmartBMSDriver`.
public struct MockSmartBMSCommandGuardPolicy: CommandGuardPolicy, Equatable, Sendable {
    public let policyID: String
    public var allowReadFrames: Bool

    public init(
        policyID: String = "guard.bms.mock",
        allowReadFrames: Bool = true
    ) {
        self.policyID = policyID
        self.allowReadFrames = allowReadFrames
    }

    public func validateOutbound(_ frame: Data, permission: BLELinkPermission) -> CommandValidationResult {
        guard allowReadFrames else {
            return .rejected(reason: "Mock BMS outbound writes disabled")
        }
        let bytes = Array(frame)
        guard bytes.count >= 4, bytes[0] == 0xDD, bytes[1] == 0xA5, (bytes[2] == 0x03 || bytes[2] == 0x04) else {
            return .rejected(reason: "Blocked non-read-only BMS command")
        }
        return .allowed
    }
}

/// Configurable opaque-box `SmartBMSDriver` for `GenericBatteryClient` & `FieldArbiter` E2E tests.
public final class MockSmartBMSDriver: SmartBMSDriver, @unchecked Sendable {
    public static let serviceUUIDString = "0000FFE0-0000-1000-8000-00805F9B34FB"
    public static let notifyUUIDString = "0000FFE1-0000-1000-8000-00805F9B34FB"
    public static let writeUUIDString = "0000FFE2-0000-1000-8000-00805F9B34FB"
    public static let defaultHandshakeCommand = Data([0xDD, 0xA5, 0x03, 0x00, 0xFF, 0xFD, 0x77])
    public static let defaultPollCommand = Data([0xDD, 0xA5, 0x04, 0x00, 0xFF, 0xFC, 0x77])

    public let pluginID: String
    public let displayName: String
    public let commandGuard: any CommandGuardPolicy
    public let defaultPollIntervalMs: Int

    private let lock = NSLock()
    private var _batteryPercent: Double
    private var _batteryVoltageVolts: Double
    private var _estimatedRangeKm: Double?
    private var _lineCurrentAmps: Double?
    private var _emittedPowerEvidenceState: PowerEvidence.State
    private var _emittedPowerEvidenceTier: PowerEvidence.EligibilityTier
    private var _supportsAdvertisements: Bool
    private var _handshakeCount: Int = 0
    private var _pollCount: Int = 0
    private var _resetCount: Int = 0
    private var _configuredProfiles: [VehicleProfile] = []
    private var _receivedNotifications: [(characteristicUUID: String, data: Data)] = []
    private var _receivedAdvertisements: [BLEDiscoveredPeripheral] = []

    public init(
        pluginID: String = "battery.smartbms.mock",
        displayName: String = "Mock Smart BMS",
        defaultPollIntervalMs: Int = 1000,
        commandGuard: any CommandGuardPolicy = MockSmartBMSCommandGuardPolicy(),
        batteryPercent: Double = 82.0,
        batteryVoltageVolts: Double = 72.6,
        estimatedRangeKm: Double? = 58.0,
        lineCurrentAmps: Double? = -4.5,
        emittedPowerEvidenceState: PowerEvidence.State = .on,
        emittedPowerEvidenceTier: PowerEvidence.EligibilityTier = .ignitionSwitched,
        supportsAdvertisements: Bool = true
    ) {
        self.pluginID = pluginID
        self.displayName = displayName
        self.defaultPollIntervalMs = defaultPollIntervalMs
        self.commandGuard = commandGuard
        self._batteryPercent = batteryPercent
        self._batteryVoltageVolts = batteryVoltageVolts
        self._estimatedRangeKm = estimatedRangeKm
        self._lineCurrentAmps = lineCurrentAmps
        self._emittedPowerEvidenceState = emittedPowerEvidenceState
        self._emittedPowerEvidenceTier = emittedPowerEvidenceTier
        self._supportsAdvertisements = supportsAdvertisements
    }

    public var linkProfile: BLELinkProfile {
        BLELinkProfile(
            slotID: .batteryBMS,
            pluginID: pluginID,
            serviceUUIDs: [Self.serviceUUIDString],
            excludedServiceUUIDs: [
                "6E400001-B5A3-F393-E0A9-E50E24DCCA9E",
                "6E400001-0000-0000-006E-696E65626F74"
            ],
            notifyCharacteristicUUIDs: [Self.notifyUUIDString],
            writeCharacteristicUUIDs: [Self.writeUUIDString],
            gattSettleDelaySeconds: 0.02
        )
    }

    public var batteryPercent: Double {
        get { lock.withLock { _batteryPercent } }
        set { lock.withLock { _batteryPercent = newValue } }
    }

    public var batteryVoltageVolts: Double {
        get { lock.withLock { _batteryVoltageVolts } }
        set { lock.withLock { _batteryVoltageVolts = newValue } }
    }

    public var estimatedRangeKm: Double? {
        get { lock.withLock { _estimatedRangeKm } }
        set { lock.withLock { _estimatedRangeKm = newValue } }
    }

    public var emittedPowerEvidenceTier: PowerEvidence.EligibilityTier {
        get { lock.withLock { _emittedPowerEvidenceTier } }
        set { lock.withLock { _emittedPowerEvidenceTier = newValue } }
    }

    public var handshakeCount: Int { lock.withLock { _handshakeCount } }
    public var pollCount: Int { lock.withLock { _pollCount } }
    public var resetCount: Int { lock.withLock { _resetCount } }
    public var configuredProfiles: [VehicleProfile] { lock.withLock { _configuredProfiles } }
    public var receivedNotifications: [(characteristicUUID: String, data: Data)] { lock.withLock { _receivedNotifications } }
    public var receivedAdvertisements: [BLEDiscoveredPeripheral] { lock.withLock { _receivedAdvertisements } }

    public func matchConfidence(for peripheral: BLEDiscoveredPeripheral, boundPeripheralID: UUID?) -> Int {
        if let boundPeripheralID, boundPeripheralID == peripheral.id {
            return 100
        }
        let upper = [peripheral.name, peripheral.localName ?? ""].joined(separator: " ").uppercased()
        if upper.contains("BMS") || upper.contains("ANT") || upper.contains("JBD") || upper.contains("JK-") {
            return 90
        }
        if peripheral.advertisedServiceUUIDs.contains(where: { $0.uppercased().contains("FFE0") }) {
            return 75
        }
        return 0
    }

    public func configure(profile: VehicleProfile) {
        lock.withLock { _configuredProfiles.append(profile) }
    }

    public func initialHandshakeCommands() -> [Data] {
        lock.withLock { _handshakeCount += 1 }
        return [Self.defaultHandshakeCommand]
    }

    public func pollCommand(nowUptime: TimeInterval) -> Data? {
        lock.withLock { _pollCount += 1 }
        return Self.defaultPollCommand
    }

    public func ingestNotification(
        data: Data,
        characteristicUUID: String,
        timestamp: Date,
        uptime: TimeInterval
    ) -> [TelemetryObservation] {
        let snapshot = lock.withLock { () -> (Double, Double, Double?, Double?, PowerEvidence.State, PowerEvidence.EligibilityTier) in
            _receivedNotifications.append((characteristicUUID, data))
            return (
                _batteryPercent,
                _batteryVoltageVolts,
                _estimatedRangeKm,
                _lineCurrentAmps,
                _emittedPowerEvidenceState,
                _emittedPowerEvidenceTier
            )
        }
        guard !data.isEmpty else { return [] }
        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        return [
            TelemetryObservation(
                origin: origin,
                observedUptime: uptime,
                timestamp: timestamp,
                lineCurrentAmps: snapshot.3,
                batteryPercent: snapshot.0,
                batteryVoltageVolts: snapshot.1,
                estimatedRangeKm: snapshot.2,
                powerEvidence: PowerEvidence(
                    origin: origin,
                    state: snapshot.4,
                    tier: snapshot.5,
                    observedUptime: uptime,
                    reason: "mock_bms_notification"
                ),
                diagnostics: ["bms.mockBytes": "\(data.count)"]
            )
        ]
    }

    public func ingestAdvertisement(
        _ peripheral: BLEDiscoveredPeripheral,
        uptime: TimeInterval
    ) -> TelemetryObservation? {
        let snapshot = lock.withLock { () -> (Bool, Double, Double, Double?, PowerEvidence.State, PowerEvidence.EligibilityTier) in
            _receivedAdvertisements.append(peripheral)
            return (
                _supportsAdvertisements,
                _batteryPercent,
                _batteryVoltageVolts,
                _estimatedRangeKm,
                _emittedPowerEvidenceState,
                _emittedPowerEvidenceTier
            )
        }
        guard snapshot.0, let mfr = peripheral.manufacturerData, !mfr.isEmpty else { return nil }
        let origin = TelemetryOrigin(domain: .batteryBMS, pluginID: pluginID, displayLabel: displayName)
        return TelemetryObservation(
            origin: origin,
            observedUptime: uptime,
            batteryPercent: snapshot.1,
            batteryVoltageVolts: snapshot.2,
            estimatedRangeKm: snapshot.3,
            powerEvidence: PowerEvidence(
                origin: origin,
                state: snapshot.4,
                tier: snapshot.5,
                observedUptime: uptime,
                reason: "mock_bms_advertisement"
            ),
            diagnostics: ["bms.advBytes": "\(mfr.count)"]
        )
    }

    public func resetSession() {
        lock.withLock { _resetCount += 1 }
    }
}

/// Configurable mock implementing `DisplayWakeCapability`, `NativeOverlayAppearanceCapability`, and `FieldYieldSubscriber`.
public final class MockDisplayWakePlugin:
    DisplayWakeCapability,
    NativeOverlayAppearanceCapability,
    FieldYieldSubscriber,
    @unchecked Sendable
{
    private let lock = NSLock()
    private var _isDisplayWakeEnabled: Bool
    private var _displayWakeState: DisplayWakeState
    private var _autoAckWake: Bool
    private var _wakeRequests: [(modeID: String?, forceIfAuthenticated: Bool)] = []
    private var _sleepRequestCount: Int = 0
    private var _overlayLightHistory: [Bool] = []
    private var _yieldedOwnershipHistory: [FieldOwnershipMap] = []

    private var _onDisplayWakeStateChanged: (@Sendable (DisplayWakeState) -> Void)?
    private var _onVehicleExitedDisplay: (@Sendable () -> Void)?

    public init(
        isDisplayWakeEnabled: Bool = true,
        initialState: DisplayWakeState = .standby,
        autoAckWake: Bool = true
    ) {
        self._isDisplayWakeEnabled = isDisplayWakeEnabled
        self._displayWakeState = initialState
        self._autoAckWake = autoAckWake
    }

    public var isDisplayWakeEnabled: Bool {
        get { lock.withLock { _isDisplayWakeEnabled } }
        set { lock.withLock { _isDisplayWakeEnabled = newValue } }
    }

    public var displayWakeState: DisplayWakeState {
        lock.withLock { _displayWakeState }
    }

    public var autoAckWake: Bool {
        get { lock.withLock { _autoAckWake } }
        set { lock.withLock { _autoAckWake = newValue } }
    }

    public var onDisplayWakeStateChanged: (@Sendable (DisplayWakeState) -> Void)? {
        get { lock.withLock { _onDisplayWakeStateChanged } }
        set { lock.withLock { _onDisplayWakeStateChanged = newValue } }
    }

    public var onVehicleExitedDisplay: (@Sendable () -> Void)? {
        get { lock.withLock { _onVehicleExitedDisplay } }
        set { lock.withLock { _onVehicleExitedDisplay = newValue } }
    }

    public var wakeRequests: [(modeID: String?, forceIfAuthenticated: Bool)] {
        lock.withLock { _wakeRequests }
    }

    public var sleepRequestCount: Int {
        lock.withLock { _sleepRequestCount }
    }

    public var overlayLightHistory: [Bool] {
        lock.withLock { _overlayLightHistory }
    }

    public var yieldedOwnershipHistory: [FieldOwnershipMap] {
        lock.withLock { _yieldedOwnershipHistory }
    }

    public func requestDisplayWake(modeID: String?, forceIfAuthenticated: Bool) {
        let mode = modeID ?? "standard"
        let (ack, cb): (Bool, (@Sendable (DisplayWakeState) -> Void)?) = lock.withLock {
            _wakeRequests.append((modeID, forceIfAuthenticated))
            _displayWakeState = _autoAckWake ? .active(modeID: mode, rttMs: 12.0) : .waking(modeID: mode)
            return (_autoAckWake, _onDisplayWakeStateChanged)
        }
        cb?(ack ? .active(modeID: mode, rttMs: 12.0) : .waking(modeID: mode))
    }

    public func requestDisplaySleep() {
        let (nextState, cb): (DisplayWakeState, (@Sendable (DisplayWakeState) -> Void)?) = lock.withLock {
            _sleepRequestCount += 1
            let state: DisplayWakeState = _isDisplayWakeEnabled ? .standby : .disabled
            _displayWakeState = state
            return (state, _onDisplayWakeStateChanged)
        }
        cb?(nextState)
    }

    public func setNativeOverlayLightAppearance(_ isLight: Bool) {
        lock.withLock { _overlayLightHistory.append(isLight) }
    }

    public func fieldOwnershipDidChange(_ ownership: FieldOwnershipMap) {
        lock.withLock { _yieldedOwnershipHistory.append(ownership) }
    }

    public func simulateVehicleExitedDisplay() {
        let (stateCb, exitCb) = lock.withLock { () -> ((@Sendable (DisplayWakeState) -> Void)?, (@Sendable () -> Void)?) in
            _displayWakeState = .exitedByVehicle
            return (_onDisplayWakeStateChanged, _onVehicleExitedDisplay)
        }
        stateCb?(.exitedByVehicle)
        exitCb?()
    }
}

// MARK: - Simulated Lingbo Peripheral Responder

/// Simulates a real Lingbo `AA 55` FOC controller peripheral over `MockBLERadioBroker` + `MockBLELinkSession`.
/// Responds to `0x01` (`0x41` basic info), `0x20` (`realCoeffHex`), and `0x22` (`realFrame1Hex`/`realFrame2Hex` or custom frames),
/// with optional MTU chunking and `FFC0` pre-subscribe authentication recording.
public final class SimulatedLingboPeripheralResponder: @unchecked Sendable {
    public static let fallbackRealFrame1Hex = "aa55266296005d000000ac141f001900190000000000920000000c43f00000002a0013001d081d08e3"
    public static let fallbackRealFrame2Hex = "aa55266204025d0000009e14790019001900000000008c0000000943b60000002a00ecff2606260642"
    public static let fallbackRealCoeffHex = "aa550d60ee01c01232006400110807e3"

    private let lock = NSLock()
    private weak var broker: MockBLERadioBroker?
    private weak var explicitSession: MockBLELinkSession?
    private var pollTask: Task<Void, Never>?

    private var lastSessionID: UUID?
    private var lastConnectCount: Int = -1
    private var processedRequestCount: Int = 0
    private var focIndex: Int = 0

    private var _basicInfoText: String
    private var _coeffFrame: Data
    private var _focFrames: [Data]
    private var _mtuChunkSize: Int?
    private var _respondToCommands: Bool = true

    private var _recordedCommands: [UInt8] = []
    private var _recordedAuthWrites: [Data] = []
    private var _sentReplyCount: Int = 0

    public init(
        broker: MockBLERadioBroker? = nil,
        session: MockBLELinkSession? = nil,
        basicInfoText: String = "LBMC72182_V3.2",
        coeffFrame: Data? = nil,
        focFrames: [Data]? = nil,
        mtuChunkSize: Int? = nil
    ) {
        self.broker = broker
        self.explicitSession = session
        self._basicInfoText = basicInfoText

        if let coeffFrame {
            self._coeffFrame = coeffFrame
        } else if let fixture = try? FixtureLoader.loadLingboRealFrames(),
                  let data = try? fixture.realCoeffData() {
            self._coeffFrame = data
        } else {
            self._coeffFrame = LingboProtocol.data(fromHex: Self.fallbackRealCoeffHex) ?? Data()
        }

        if let focFrames, !focFrames.isEmpty {
            self._focFrames = focFrames
        } else if let fixture = try? FixtureLoader.loadLingboRealFrames(),
                  let f1 = try? fixture.realFrame1Data(),
                  let f2 = try? fixture.realFrame2Data() {
            self._focFrames = [f1, f2]
        } else {
            let f1 = LingboProtocol.data(fromHex: Self.fallbackRealFrame1Hex) ?? Data()
            let f2 = LingboProtocol.data(fromHex: Self.fallbackRealFrame2Hex) ?? Data()
            self._focFrames = [f1, f2]
        }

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

    public var recordedCommands: [UInt8] { lock.withLock { _recordedCommands } }
    public var recordedAuthWrites: [Data] { lock.withLock { _recordedAuthWrites } }
    public var recordedAuthStrings: [String] {
        recordedAuthWrites.compactMap { String(data: $0, encoding: .utf8) }
    }
    public var sentReplyCount: Int { lock.withLock { _sentReplyCount } }

    public func setFOCFrames(_ frames: [Data]) {
        lock.withLock {
            _focFrames = frames
            focIndex = 0
        }
    }

    public func setCoeffFrame(_ frame: Data) {
        lock.withLock { _coeffFrame = frame }
    }

    public func resetStats() {
        lock.withLock {
            _recordedCommands.removeAll()
            _recordedAuthWrites.removeAll()
            _sentReplyCount = 0
        }
    }

    /// Starts background polling of `MockBLELinkSession.sentWriteRequests`.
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

    /// Processes any newly queued outbound writes on the active `.controller` `MockBLELinkSession`.
    public func processPendingWrites() {
        guard let session = lock.withLock({ explicitSession }) ?? broker?.session(for: .controller) else {
            return
        }
        guard session.state.isConnected else { return }

        let sessionID = session.sessionID
        let connectCount = session.connectCount
        let requests = session.sentWriteRequests
        let attemptToken = session.activeAttemptToken

        var repliesToSend: [Data] = []
        var chunkSize: Int?

        lock.withLock {
            if lastSessionID != sessionID || lastConnectCount != connectCount {
                lastSessionID = sessionID
                lastConnectCount = connectCount
                processedRequestCount = 0
            }
            chunkSize = _mtuChunkSize

            guard processedRequestCount < requests.count else { return }
            let pending = requests[processedRequestCount...]
            processedRequestCount = requests.count

            for req in pending {
                if let charUUID = req.characteristicUUID,
                   BLERadioUUID.matches(charUUID, LingboProtocol.authCharacteristicUUIDString) {
                    _recordedAuthWrites.append(req.data)
                    continue
                }

                let bytes = Array(req.data)
                guard bytes.count >= 5, bytes[0] == 0xAA, bytes[1] == 0x55 else { continue }
                let cmd = bytes[3]
                _recordedCommands.append(cmd)

                guard _respondToCommands else { continue }
                switch cmd {
                case LingboReadOnlyCommand.queryControllerBasic.rawValue:
                    repliesToSend.append(Self.makeControllerBasicFrame(text: _basicInfoText))
                    _sentReplyCount += 1

                case LingboReadOnlyCommand.queryMotorCoeff.rawValue:
                    if !_coeffFrame.isEmpty {
                        repliesToSend.append(_coeffFrame)
                        _sentReplyCount += 1
                    }

                case LingboReadOnlyCommand.queryFOCMonitor.rawValue:
                    if !_focFrames.isEmpty {
                        let frame = _focFrames[focIndex % _focFrames.count]
                        focIndex += 1
                        repliesToSend.append(frame)
                        _sentReplyCount += 1
                    }

                default:
                    break
                }
            }
        }

        for reply in repliesToSend {
            deliverNotification(reply, on: session, mtuChunkSize: chunkSize, attemptToken: attemptToken)
        }
    }

    private func deliverNotification(
        _ data: Data,
        on session: MockBLELinkSession,
        mtuChunkSize: Int?,
        attemptToken: UInt64
    ) {
        guard let mtuChunkSize, mtuChunkSize > 0, data.count > mtuChunkSize else {
            session.simulateIncomingValue(
                characteristicUUID: LingboProtocol.notifyUUIDString,
                data: data,
                attemptToken: attemptToken
            )
            return
        }
        let bytes = Array(data)
        var offset = 0
        while offset < bytes.count {
            let end = min(offset + mtuChunkSize, bytes.count)
            session.simulateIncomingValue(
                characteristicUUID: LingboProtocol.notifyUUIDString,
                data: Data(bytes[offset..<end]),
                attemptToken: attemptToken
            )
            offset = end
        }
    }

    /// Builds a checksum-valid `0x41` QueryControllerBasic reply frame.
    public static func makeControllerBasicFrame(text: String) -> Data {
        let body = Array(text.utf8.prefix(120))
        let len = UInt8(truncatingIfNeeded: 1 + body.count + 1)
        var bytes: [UInt8] = [0xAA, 0x55, len, LingboProtocol.replyControllerBasic]
        bytes.append(contentsOf: body)
        bytes.append(LingboProtocol.checksum(of: bytes))
        return Data(bytes)
    }

    /// Builds a checksum-valid 41-byte `0x62` QueryFOCMonitor reply frame for custom telemetry tests.
    public static func makeFOCMonitorFrame(
        rpm: Int16,
        vdc: Double,
        idc: Double,
        phaseCurrentSquared: UInt32 = 100,
        ecuTemp: UInt16 = 28,
        motorTemp: UInt16 = 34,
        gear: UInt8 = 3,
        faultFlags: UInt32 = 0
    ) -> Data {
        var bytes = [UInt8](repeating: 0, count: 41)
        bytes[0] = 0xAA
        bytes[1] = 0x55
        bytes[2] = 0x26
        bytes[3] = LingboProtocol.replyFOCMonitor

        let rpmRaw = UInt16(bitPattern: rpm)
        bytes[4] = UInt8(rpmRaw & 0xFF)
        bytes[5] = UInt8(rpmRaw >> 8)

        bytes[6] = UInt8(phaseCurrentSquared & 0xFF)
        bytes[7] = UInt8((phaseCurrentSquared >> 8) & 0xFF)
        bytes[8] = UInt8((phaseCurrentSquared >> 16) & 0xFF)
        bytes[9] = UInt8((phaseCurrentSquared >> 24) & 0xFF)

        let vdcRaw = UInt16(max(0, min(20_000, Int((vdc * 100.0).rounded()))))
        bytes[10] = UInt8(vdcRaw & 0xFF)
        bytes[11] = UInt8(vdcRaw >> 8)

        let idcScaled = Int((idc * 50.0).rounded())
        let idcClamped = Int16(max(Int(Int16.min) + 1, min(Int(Int16.max) - 1, idcScaled)))
        let idcRaw = UInt16(bitPattern: idcClamped)
        bytes[12] = UInt8(idcRaw & 0xFF)
        bytes[13] = UInt8(idcRaw >> 8)

        bytes[14] = UInt8(ecuTemp & 0xFF)
        bytes[15] = UInt8(ecuTemp >> 8)

        bytes[16] = UInt8(motorTemp & 0xFF)
        bytes[17] = UInt8(motorTemp >> 8)

        bytes[18] = UInt8(faultFlags & 0xFF)
        bytes[19] = UInt8((faultFlags >> 8) & 0xFF)
        bytes[20] = UInt8((faultFlags >> 16) & 0xFF)
        bytes[21] = UInt8((faultFlags >> 24) & 0xFF)

        bytes[26] = gear
        bytes[27] = 0x43
        bytes[40] = LingboProtocol.checksum(of: Array(bytes[0..<40]))
        return Data(bytes)
    }
}

// MARK: - Simulated Ninebot Vehicle Responder

/// Genuine Enc2 vehicle-head responder using `NinebotEnc2Cipher` & `NinebotEnc2Frame` over `MockBLERadioBroker`.
/// Supports `0x5B` (`PRE_COMM`), `0x5C` (`PAIR` with P-button readiness/rejection), `0x5D` (`AUTH`),
/// `0x23:0x71` TFT wake/stop/keepalive, `0x23:0x06` native overlay appearance, and all `0x01` telemetry registers.
public final class SimulatedNinebotVehicleResponder: @unchecked Sendable {
    public enum PairingBehavior: Equatable, Sendable {
        case requirePButton
        case immediateAccept(afterAttempts: Int = 2)
        case rejectNoReady
        case rejectAfterReady
        case prematurePButtonFault
    }

    private let lock = NSLock()
    private weak var broker: MockBLERadioBroker?
    private weak var explicitSession: MockBLELinkSession?
    private var pollTask: Task<Void, Never>?

    private var lastSessionID: UUID?
    private var lastConnectCount: Int = -1
    private var processedRequestCount: Int = 0
    private var gattNameDelivered: Bool = false

    private let cipher = NinebotEnc2Cipher()
    private var activeChannel: NinebotNUSChannel = .nordic
    private var pairingAttemptsInRound: Int = 0
    private var pButtonPressed: Bool = false

    // Vehicle Identity & Pairing State
    private var _btName: String
    private var _sn: Data
    private var _authParam: Data
    private var _storedPassword: Data
    private var _bleBoardAddr: UInt8
    private var _vcuBoardAddr: UInt8
    private var _tftBoardAddr: UInt8
    private var _acceptAnyBoardAddr: Bool = false
    private var _pairingBehavior: PairingBehavior = .requirePButton
    private var _rejectAuth: Bool = false
    private var _respondToPrecomm: Bool = true
    private var _mtuChunkSize: Int?

    // Telemetry Registers
    private var _batteryPercent: UInt8 = 85
    private var _voltageVolts: Double = 54.6
    private var _estimatedRangeKm: Double = 48.5
    private var _remainingRangeKm: Double = 46.0
    private var _disStatusRaw: UInt16 = 0x0001
    private var _mainPowerOn: Bool = true
    private var _referenceSpeedKmh: Double = 32.5
    private var _powerWatts: Double = 650.0
    private var _deciWattsSPDEncoding: Bool = false
    private var _tpmsEnabled: Bool = true
    private var _frontPressureBar: Double = 2.40
    private var _rearPressureBar: Double = 2.60
    private var _frontTempC: Double = 28.0
    private var _rearTempC: Double = 30.0
    private var _suppressedFields: Set<NinebotRegisterField> = []
    private var _suppressTFTAck: Bool = false

    // Recorded Trace
    private var _receivedCommands: [UInt8] = []
    private var _receivedRegisterReads: [(board: UInt8, register: UInt8)] = []
    private var _tftStartModes: [UInt8] = []
    private var _tftStopCount: Int = 0
    private var _tftKeepaliveCount: Int = 0
    private var _tftAckExitCount: Int = 0
    private var _overlayLightHistory: [Bool] = []
    private var _precommDecryptFailures: Int = 0
    private var _authSuccessCount: Int = 0

    public init(
        broker: MockBLERadioBroker? = nil,
        session: MockBLELinkSession? = nil,
        btName: String = "Ninebot_E2E",
        sn: Data = Data("N2GTC2401A0001".utf8),
        authParam: Data = Data((0x10..<0x20)),
        storedPassword: Data = Data((0xA0..<0xB0)),
        bleBoardAddr: UInt8 = 0x04,
        vcuBoardAddr: UInt8 = 0x09,
        tftBoardAddr: UInt8 = 0x23,
        mtuChunkSize: Int? = nil
    ) {
        self.broker = broker
        self.explicitSession = session
        self._btName = btName
        self._sn = sn
        self._authParam = authParam.count == 16 ? authParam : Data((0x10..<0x20))
        self._storedPassword = storedPassword.count == 16 ? storedPassword : Data((0xA0..<0xB0))
        self._bleBoardAddr = bleBoardAddr
        self._vcuBoardAddr = vcuBoardAddr
        self._tftBoardAddr = tftBoardAddr
        self._mtuChunkSize = mtuChunkSize
    }

    deinit {
        pollTask?.cancel()
    }

    // MARK: - Thread-Safe Configuration Properties

    public var btName: String {
        get { lock.withLock { _btName } }
        set { lock.withLock { _btName = newValue } }
    }

    public var storedPassword: Data {
        get { lock.withLock { _storedPassword } }
        set { lock.withLock { _storedPassword = newValue } }
    }

    public var bleBoardAddr: UInt8 {
        get { lock.withLock { _bleBoardAddr } }
        set { lock.withLock { _bleBoardAddr = newValue } }
    }

    public var vcuBoardAddr: UInt8 {
        get { lock.withLock { _vcuBoardAddr } }
        set { lock.withLock { _vcuBoardAddr = newValue } }
    }

    public var acceptAnyBoardAddr: Bool {
        get { lock.withLock { _acceptAnyBoardAddr } }
        set { lock.withLock { _acceptAnyBoardAddr = newValue } }
    }

    public var pairingBehavior: PairingBehavior {
        get { lock.withLock { _pairingBehavior } }
        set {
            lock.withLock {
                _pairingBehavior = newValue
                pairingAttemptsInRound = 0
                if case .immediateAccept = newValue {
                    pButtonPressed = false
                }
            }
        }
    }

    public var rejectAuth: Bool {
        get { lock.withLock { _rejectAuth } }
        set { lock.withLock { _rejectAuth = newValue } }
    }

    public var respondToPrecomm: Bool {
        get { lock.withLock { _respondToPrecomm } }
        set { lock.withLock { _respondToPrecomm = newValue } }
    }

    public var mtuChunkSize: Int? {
        get { lock.withLock { _mtuChunkSize } }
        set { lock.withLock { _mtuChunkSize = newValue } }
    }

    public var batteryPercent: UInt8 {
        get { lock.withLock { _batteryPercent } }
        set { lock.withLock { _batteryPercent = newValue } }
    }

    public var voltageVolts: Double {
        get { lock.withLock { _voltageVolts } }
        set { lock.withLock { _voltageVolts = newValue } }
    }

    public var estimatedRangeKm: Double {
        get { lock.withLock { _estimatedRangeKm } }
        set { lock.withLock { _estimatedRangeKm = newValue } }
    }

    public var remainingRangeKm: Double {
        get { lock.withLock { _remainingRangeKm } }
        set { lock.withLock { _remainingRangeKm = newValue } }
    }

    public var disStatusRaw: UInt16 {
        get { lock.withLock { _disStatusRaw } }
        set { lock.withLock { _disStatusRaw = newValue } }
    }

    public var mainPowerOn: Bool {
        get { lock.withLock { _mainPowerOn } }
        set { lock.withLock { _mainPowerOn = newValue } }
    }

    public var referenceSpeedKmh: Double {
        get { lock.withLock { _referenceSpeedKmh } }
        set { lock.withLock { _referenceSpeedKmh = newValue } }
    }

    public var powerWatts: Double {
        get { lock.withLock { _powerWatts } }
        set { lock.withLock { _powerWatts = newValue } }
    }

    public var deciWattsSPDEncoding: Bool {
        get { lock.withLock { _deciWattsSPDEncoding } }
        set { lock.withLock { _deciWattsSPDEncoding = newValue } }
    }

    public var tpmsEnabled: Bool {
        get { lock.withLock { _tpmsEnabled } }
        set { lock.withLock { _tpmsEnabled = newValue } }
    }

    public var suppressedFields: Set<NinebotRegisterField> {
        get { lock.withLock { _suppressedFields } }
        set { lock.withLock { _suppressedFields = newValue } }
    }

    public var suppressTFTAck: Bool {
        get { lock.withLock { _suppressTFTAck } }
        set { lock.withLock { _suppressTFTAck = newValue } }
    }

    public func setTirePressure(frontBar: Double, rearBar: Double, frontTempC: Double = 28.0, rearTempC: Double = 30.0) {
        lock.withLock {
            _frontPressureBar = frontBar
            _rearPressureBar = rearBar
            _frontTempC = frontTempC
            _rearTempC = rearTempC
        }
    }

    public func setVehicleUnlockedReady(_ unlocked: Bool) {
        lock.withLock {
            _mainPowerOn = unlocked
            _disStatusRaw = unlocked ? 0x0001 : 0x0000
        }
    }

    public func pressPButton() {
        lock.withLock { pButtonPressed = true }
    }

    public func resetPairingState() {
        lock.withLock {
            pButtonPressed = false
            pairingAttemptsInRound = 0
        }
    }

    // MARK: - Recorded Inspection

    public var receivedCommands: [UInt8] { lock.withLock { _receivedCommands } }
    public var receivedRegisterReads: [(board: UInt8, register: UInt8)] { lock.withLock { _receivedRegisterReads } }
    public var tftStartModes: [UInt8] { lock.withLock { _tftStartModes } }
    public var tftStopCount: Int { lock.withLock { _tftStopCount } }
    public var tftKeepaliveCount: Int { lock.withLock { _tftKeepaliveCount } }
    public var tftAckExitCount: Int { lock.withLock { _tftAckExitCount } }
    public var overlayLightHistory: [Bool] { lock.withLock { _overlayLightHistory } }
    public var precommDecryptFailures: Int { lock.withLock { _precommDecryptFailures } }
    public var authSuccessCount: Int { lock.withLock { _authSuccessCount } }

    // MARK: - Lifecycle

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

    /// Sends an unsolicited TFT keepalive poll (`0x23 -> 0x3E cmd=0x71 idx=0x30`) over the active session.
    @discardableResult
    public func sendTFTKeepaliveProbe(channel: NinebotNUSChannel? = nil) -> Bool {
        sendUnsolicitedTFTFrame(idx: 0x30, payload: Data([0x01]), channel: channel)
    }

    /// Sends an unsolicited TFT display exit notification (`0x23 -> 0x3E cmd=0x71 idx=0xFF`) over the active session.
    @discardableResult
    public func sendVehicleExitDisplay(channel: NinebotNUSChannel? = nil) -> Bool {
        sendUnsolicitedTFTFrame(idx: 0xFF, payload: Data(), channel: channel)
    }

    private func sendUnsolicitedTFTFrame(idx: UInt8, payload: Data, channel: NinebotNUSChannel?) -> Bool {
        guard let session = lock.withLock({ explicitSession }) ?? broker?.session(for: .vehicleHead),
              session.state.isConnected else {
            return false
        }
        let attemptToken = session.activeAttemptToken
        var wireToSend: Data?
        var targetNotifyUUID = NinebotNUSChannel.nordic.notifyCharacteristicUUID
        var chunkSize: Int?

        lock.withLock {
            let ch = channel ?? activeChannel
            targetNotifyUUID = ch.notifyCharacteristicUUID
            chunkSize = _mtuChunkSize
            cipher.setKey(_storedPassword, _authParam)
            let frame = NinebotEnc2Frame(
                src: _tftBoardAddr,
                dst: NinebotEnc2Frame.appAddress,
                cmd: 0x71,
                idx: idx,
                payload: payload
            )
            if let encrypted = try? cipher.encrypt(frame.encode()) {
                wireToSend = encrypted.wire
            }
        }

        guard let wireToSend else { return false }
        deliverNotification(wireToSend, characteristicUUID: targetNotifyUUID, on: session, mtuChunkSize: chunkSize, attemptToken: attemptToken)
        return true
    }

    /// Processes any pending read/write requests on the active `.vehicleHead` `MockBLELinkSession`.
    public func processPendingWrites() {
        guard let session = lock.withLock({ explicitSession }) ?? broker?.session(for: .vehicleHead) else {
            return
        }
        guard session.state.isConnected else { return }

        let sessionID = session.sessionID
        let connectCount = session.connectCount
        let requests = session.sentWriteRequests
        let readReqs = session.readRequests
        let attemptToken = session.activeAttemptToken

        var gattNamePayload: Data?
        var outboundReplies: [(characteristicUUID: String, data: Data)] = []
        var chunkSize: Int?

        lock.withLock {
            if lastSessionID != sessionID || lastConnectCount != connectCount {
                lastSessionID = sessionID
                lastConnectCount = connectCount
                processedRequestCount = 0
                gattNameDelivered = false
                cipher.reset()
            }
            chunkSize = _mtuChunkSize

            if !gattNameDelivered,
               readReqs.contains(where: { BLERadioUUID.matches($0, NinebotTelemetrySession.deviceNameUUID) }),
               !_btName.isEmpty {
                gattNameDelivered = true
                gattNamePayload = Data(_btName.utf8)
            }

            guard processedRequestCount < requests.count else { return }
            let pending = requests[processedRequestCount...]
            processedRequestCount = requests.count

            for req in pending {
                let channel = resolveChannel(forWriteCharacteristic: req.characteristicUUID)
                activeChannel = channel
                if let reply = handleOutboundWireLocked(req.data) {
                    outboundReplies.append((channel.notifyCharacteristicUUID, reply))
                }
            }
        }

        if let gattNamePayload {
            session.simulateIncomingValue(
                characteristicUUID: NinebotTelemetrySession.deviceNameUUID,
                data: gattNamePayload,
                attemptToken: attemptToken
            )
        }

        for item in outboundReplies {
            deliverNotification(
                item.data,
                characteristicUUID: item.characteristicUUID,
                on: session,
                mtuChunkSize: chunkSize,
                attemptToken: attemptToken
            )
        }
    }

    // MARK: - Internal Enc2 State Machine (Lock Held)

    private func handleOutboundWireLocked(_ wire: Data) -> Data? {
        let bytes = Array(wire)
        guard bytes.count >= 13 else { return nil }
        let wireSerial = UInt16(bytes[bytes.count - 2]) << 8 | UInt16(bytes[bytes.count - 1])

        let trimmedName = _btName.trimmingCharacters(in: .whitespacesAndNewlines)
        let key1Data: Data? = trimmedName.isEmpty ? nil : Data(trimmedName.utf8.suffix(16))

        // PRE_COMM (0x5B) uses serial == 0
        if wireSerial == 0 {
            cipher.reset()
            cipher.setKey(key1Data, nil)
            do {
                let (plain, _) = try cipher.decrypt(wire)
                let frame = try NinebotEnc2Frame.decode(plain)
                _receivedCommands.append(frame.cmd)
                guard frame.cmd == 0x5B, _respondToPrecomm else { return nil }
                guard _acceptAnyBoardAddr || frame.dst == _bleBoardAddr else { return nil }

                let replyPayload = _authParam + _sn
                let reply = NinebotEnc2Frame(
                    src: frame.dst,
                    dst: NinebotEnc2Frame.appAddress,
                    cmd: 0x5B,
                    idx: 0,
                    payload: replyPayload
                )
                let (replyWire, _) = try cipher.encrypt(reply.encode())
                try cipher.setAuth(_authParam)
                cipher.startSerial()
                return replyWire
            } catch {
                _precommDecryptFailures += 1
                return nil
            }
        }

        // Post-PRE_COMM: try key1 + authParam (0x5C) first, then pwd + authParam (0x5D / telemetry)
        var decrypted: (frame: NinebotEnc2Frame, usedPairingKey: Bool)?
        cipher.setKey(key1Data, _authParam)
        if let res = try? cipher.decrypt(wire), let f = try? NinebotEnc2Frame.decode(res.plain) {
            decrypted = (f, true)
        } else {
            cipher.setKey(_storedPassword, _authParam)
            if let res = try? cipher.decrypt(wire), let f = try? NinebotEnc2Frame.decode(res.plain) {
                decrypted = (f, false)
            }
        }

        guard let (frame, usedPairingKey) = decrypted else {
            return nil
        }

        _receivedCommands.append(frame.cmd)

        switch frame.cmd {
        case 0x5C:
            guard usedPairingKey else { return nil }
            return handlePairing0x5CLocked(frame: frame, key1Data: key1Data)

        case 0x5D:
            guard !usedPairingKey else { return nil }
            let replyIdx: UInt8 = _rejectAuth ? 0x00 : 0x01
            if !_rejectAuth {
                _authSuccessCount += 1
            }
            let reply = NinebotEnc2Frame(
                src: frame.dst,
                dst: NinebotEnc2Frame.appAddress,
                cmd: 0x5D,
                idx: replyIdx,
                payload: Data()
            )
            cipher.setKey(_storedPassword, _authParam)
            return try? cipher.encrypt(reply.encode()).wire

        case 0x01:
            return handleRegisterReadLocked(frame: frame)

        case 0x71:
            return handleTFTCommandLocked(frame: frame)

        case NinebotNativeOverlayCommand.commandCode:
            if frame.idx == NinebotNativeOverlayCommand.indexByte, let first = frame.payload.first {
                _overlayLightHistory.append(first == 0x01)
            }
            return nil

        default:
            return nil
        }
    }

    private func handlePairing0x5CLocked(frame: NinebotEnc2Frame, key1Data: Data?) -> Data? {
        pairingAttemptsInRound += 1
        cipher.setKey(key1Data, _authParam)

        switch _pairingBehavior {
        case .rejectNoReady:
            return nil

        case .prematurePButtonFault:
            // Simulate a premature stale 13-byte packet with wireSerial == 2 encrypted with a mismatched key
            let bogusCipher = NinebotEnc2Cipher()
            bogusCipher.setKey(Data(repeating: 0x55, count: 16), _authParam)
            bogusCipher.startSerial()
            let bogusFrame = NinebotEnc2Frame(src: frame.dst, dst: NinebotEnc2Frame.appAddress, cmd: 0x5C, idx: 1)
            return try? bogusCipher.encrypt(bogusFrame.encode()).wire

        case .rejectAfterReady:
            let ready = NinebotEnc2Frame(src: frame.dst, dst: NinebotEnc2Frame.appAddress, cmd: 0x5C, idx: 0)
            return try? cipher.encrypt(ready.encode()).wire

        case .requirePButton:
            let accepted = pButtonPressed && frame.payload.count == 16
            if accepted {
                _storedPassword = frame.payload
            }
            let reply = NinebotEnc2Frame(
                src: frame.dst,
                dst: NinebotEnc2Frame.appAddress,
                cmd: 0x5C,
                idx: accepted ? 1 : 0
            )
            return try? cipher.encrypt(reply.encode()).wire

        case .immediateAccept(let afterAttempts):
            let accepted = pairingAttemptsInRound >= max(1, afterAttempts) && frame.payload.count == 16
            if accepted {
                _storedPassword = frame.payload
            }
            let reply = NinebotEnc2Frame(
                src: frame.dst,
                dst: NinebotEnc2Frame.appAddress,
                cmd: 0x5C,
                idx: accepted ? 1 : 0
            )
            return try? cipher.encrypt(reply.encode()).wire
        }
    }

    private func handleRegisterReadLocked(frame: NinebotEnc2Frame) -> Data? {
        let board = frame.dst
        let reg = frame.idx
        _receivedRegisterReads.append((board: board, register: reg))

        let payload: Data?
        switch (board, reg) {
        case (0x01, 0xB5):
            guard !_suppressedFields.contains(.battery) else { return nil }
            payload = Data([_batteryPercent, 0x00])

        case (_vcuBoardAddr, 0x03), (0x09, 0x03), (0x16, 0x03):
            guard !_suppressedFields.contains(.mainPower) else { return nil }
            payload = _mainPowerOn ? Data([0x01, 0x00]) : Data([0x00, 0x00])

        case (0x01, 0xB2):
            guard !_suppressedFields.contains(.disStatus) else { return nil }
            payload = Self.encodeU16(_disStatusRaw)

        case (0x01, 0xAF):
            guard !_suppressedFields.contains(.estimatedRange) else { return nil }
            let raw = UInt16(max(0, min(4999, Int((_estimatedRangeKm * 10.0).rounded()))))
            payload = Self.encodeU16(raw)

        case (0x01, 0x25):
            guard !_suppressedFields.contains(.remainingRange) else { return nil }
            let raw = UInt16(max(0, min(4999, Int((_remainingRangeKm * 10.0).rounded()))))
            payload = Self.encodeU16(raw)

        case (0x01, 0x33):
            guard !_suppressedFields.contains(.voltage) else { return nil }
            let raw = UInt16(max(0, min(12_000, Int((_voltageVolts * 100.0).rounded()))))
            payload = Self.encodeU16(raw)

        case (_bleBoardAddr, 0x8A), (0x04, 0x8A), (0x21, 0x8A):
            guard _tpmsEnabled, !_suppressedFields.contains(.tirePressure) else { return nil }
            var tpms = [UInt8](repeating: 0, count: TirePressureReading.ninebotPayloadLength)
            tpms[2] = UInt8(max(1, min(255, Int((_rearPressureBar * 50.0).rounded()))))
            tpms[3] = UInt8(max(1, min(255, Int((_frontPressureBar * 50.0).rounded()))))
            tpms[4] = UInt8(max(1, min(255, Int((_rearTempC + 40.0).rounded()))))
            tpms[5] = UInt8(max(1, min(255, Int((_frontTempC + 40.0).rounded()))))
            payload = Data(tpms)

        case (0x01, 0x26):
            guard !_suppressedFields.contains(.referenceSpeed) else { return nil }
            let raw = UInt16(max(0, min(3000, Int((_referenceSpeedKmh * 10.0).rounded()))))
            payload = Self.encodeU16(raw)

        case (0x01, 0xBD):
            guard !_suppressedFields.contains(.power) else { return nil }
            if _deciWattsSPDEncoding {
                let raw = UInt16(max(0, min(65_000, Int((_powerWatts * 10.0).rounded()))))
                payload = Self.encodeU16(raw)
            } else {
                let signed = Int16(max(Int(Int16.min) + 1, min(Int(Int16.max) - 1, Int(_powerWatts.rounded()))))
                payload = Self.encodeU16(UInt16(bitPattern: signed))
            }

        default:
            payload = nil
        }

        guard let payload else { return nil }
        let reply = NinebotEnc2Frame(
            src: board,
            dst: NinebotEnc2Frame.appAddress,
            cmd: 0x01,
            idx: reg,
            payload: payload
        )
        cipher.setKey(_storedPassword, _authParam)
        return try? cipher.encrypt(reply.encode()).wire
    }

    private func handleTFTCommandLocked(frame: NinebotEnc2Frame) -> Data? {
        switch frame.idx {
        case 0x00:
            let modeByte = frame.payload.first ?? 0x00
            if modeByte == 0x00 {
                _tftStopCount += 1
                return nil
            } else {
                _tftStartModes.append(modeByte)
                guard !_suppressTFTAck else { return nil }
                let ack = NinebotEnc2Frame(
                    src: frame.dst,
                    dst: NinebotEnc2Frame.appAddress,
                    cmd: 0x71,
                    idx: 0x00,
                    payload: Data([0x01])
                )
                cipher.setKey(_storedPassword, _authParam)
                return try? cipher.encrypt(ack.encode()).wire
            }

        case 0x30:
            _tftKeepaliveCount += 1
            return nil

        case 0xFF:
            _tftAckExitCount += 1
            return nil

        default:
            return nil
        }
    }

    private func resolveChannel(forWriteCharacteristic uuid: String?) -> NinebotNUSChannel {
        guard let uuid else { return activeChannel }
        if BLERadioUUID.matches(uuid, NinebotNUSChannel.ninebot.writeCharacteristicUUID) {
            return .ninebot
        }
        return .nordic
    }

    private func deliverNotification(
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
        let bytes = Array(data)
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

    private static func encodeU16(_ value: UInt16) -> Data {
        Data([UInt8(value & 0xFF), UInt8(value >> 8)])
    }
}
