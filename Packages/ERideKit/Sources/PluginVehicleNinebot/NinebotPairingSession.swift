import ERideDomain
import Foundation

/// Short-lived Release-available pairing & credential-management session (isolated `0x5C` key-write flow).
/// Must be released immediately once pairing, verification, or cancellation completes.
public final class NinebotPairingSession: @unchecked Sendable {
    public struct HandshakeStepResult: Equatable, Sendable {
        public var authParam: Data
        public var sn: Data
        public var ok: Bool
        public var idx: UInt8
        public var key1: String
        public var channel: NinebotNUSChannel
        public var bleBoardAddr: UInt8

        public init(
            authParam: Data,
            sn: Data,
            ok: Bool,
            idx: UInt8,
            key1: String,
            channel: NinebotNUSChannel,
            bleBoardAddr: UInt8
        ) {
            self.authParam = authParam
            self.sn = sn
            self.ok = ok
            self.idx = idx
            self.key1 = key1
            self.channel = channel
            self.bleBoardAddr = bleBoardAddr
        }
    }

    public struct AutoProbeHit: Equatable, Sendable {
        public var key1: String
        public var channel: NinebotNUSChannel
        public var bleBoardAddr: UInt8
        public var authParam: Data
        public var sn: Data

        public init(
            key1: String,
            channel: NinebotNUSChannel,
            bleBoardAddr: UInt8,
            authParam: Data,
            sn: Data
        ) {
            self.key1 = key1
            self.channel = channel
            self.bleBoardAddr = bleBoardAddr
            self.authParam = authParam
            self.sn = sn
        }
    }

    private let stateLock = NSLock()
    private let bleQueue = DispatchQueue(label: "com.eridekit.ninebot.pairing", qos: .userInitiated)

    private var _onLog: (@Sendable (String) -> Void)?
    private var _availableChannels: [NinebotNUSChannel] = []
    private var _activeChannel: NinebotNUSChannel = .nordic
    private var _activeBLEBoardAddr: UInt8 = 0x04
    private var _gattDeviceName: String = ""
    private var _scanDeviceName: String = ""

    public var onLog: (@Sendable (String) -> Void)? {
        get { stateLock.withLock { _onLog } }
        set { stateLock.withLock { _onLog = newValue } }
    }

    public var availableChannels: [NinebotNUSChannel] {
        stateLock.withLock { _availableChannels }
    }

    public var activeChannel: NinebotNUSChannel {
        stateLock.withLock { _activeChannel }
    }

    public var activeBLEBoardAddr: UInt8 {
        stateLock.withLock { _activeBLEBoardAddr }
    }

    public var gattDeviceName: String {
        stateLock.withLock { _gattDeviceName }
    }

    public var nameCandidates: [String] {
        stateLock.withLock {
            var out: [String] = []
            for s in [_gattDeviceName, _scanDeviceName] where !s.isEmpty {
                if !out.contains(s) { out.append(s) }
            }
            return out
        }
    }

    private var broker: (any BLERadioBrokerProtocol)?
    private var secretStore: (any SecretStoreProtocol)?
    private var logger: (any RideLoggerProtocol)?
    private var linkSession: (any BLELinkSessionProtocol)?
    private var leasedPeripheralID: UUID?
    private var sessionEpoch: UInt64 = 0

    private let cipher = NinebotEnc2Cipher()
    private let nordicAssembler = NinebotEnc2Assembler()
    private let ninebotAssembler = NinebotEnc2Assembler()
    private var cachedChannel: NinebotNUSChannel = .nordic
    private var cachedBoardAddr: UInt8 = 0x04
    private var cachedGattName: String = ""
    private var cachedScanName: String = ""
    private var inbox: [(channel: NinebotNUSChannel, wire: Data)] = []
    private var rawBytesReceived: Int = 0
    private var _released: Bool = false
    private var activeConnectTask: Task<Void, Error>?

    private var released: Bool {
        get { stateLock.withLock { _released } }
        set { stateLock.withLock { _released = newValue } }
    }

    public init(
        broker: (any BLERadioBrokerProtocol)? = nil,
        secretStore: (any SecretStoreProtocol)? = nil,
        logger: (any RideLoggerProtocol)? = nil
    ) {
        self.broker = broker
        self.secretStore = secretStore
        self.logger = logger
    }

    deinit {
        let task = stateLock.withLock { () -> Task<Void, Error>? in
            let t = activeConnectTask
            activeConnectTask = nil
            return t
        }
        task?.cancel()
        let session = linkSession
        let activeBroker = broker
        let pid = leasedPeripheralID
        bleQueue.async {
            session?.onValueReceived = nil
            session?.onCharacteristicsDiscovered = nil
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

    // MARK: - Connection & Lease Management

    public func connect(
        deviceID: UUID,
        scanName: String = "",
        broker: (any BLERadioBrokerProtocol)? = nil,
        logger: (any RideLoggerProtocol)? = nil
    ) async throws {
        guard !released else {
            throw NinebotEnc2Error.message("配对会话已释放")
        }
        if let broker {
            await withCheckedContinuation { cont in
                bleQueue.async {
                    self.broker = broker
                    if let logger { self.logger = logger }
                    cont.resume()
                }
            }
        }

        let (activeBroker, epoch): (any BLERadioBrokerProtocol, UInt64) = try await withCheckedThrowingContinuation { cont in
            bleQueue.async { [weak self] in
                guard let self, !self.released else {
                    cont.resume(throwing: NinebotEnc2Error.message("配对会话已释放"))
                    return
                }
                guard let b = self.broker else {
                    cont.resume(throwing: NinebotEnc2Error.message("缺少蓝牙调度器"))
                    return
                }
                self.releaseLinkOnQueue()
                self.sessionEpoch &+= 1
                let currentEpoch = self.sessionEpoch
                guard b.acquireLease(peripheralID: deviceID, for: .vehicleHead) else {
                    cont.resume(throwing: NinebotEnc2Error.message("九号蓝牙租约被其他硬件槽位占用"))
                    return
                }
                self.leasedPeripheralID = deviceID
                self.cachedScanName = scanName
                self.cachedGattName = ""
                self.stateLock.withLock {
                    self._scanDeviceName = scanName
                    self._gattDeviceName = ""
                }
                cont.resume(returning: (b, currentEpoch))
            }
        }

        let linkProfile = BLELinkProfile(
            slotID: .vehicleHead,
            pluginID: NinebotTelemetrySession.pluginID,
            serviceUUIDs: [NinebotTelemetrySession.nordicServiceUUID, NinebotTelemetrySession.ninebotServiceUUID],
            notifyCharacteristicUUIDs: [NinebotTelemetrySession.nordicNotifyUUID, NinebotTelemetrySession.ninebotNotifyUUID],
            writeCharacteristicUUIDs: [NinebotTelemetrySession.nordicWriteUUID, NinebotTelemetrySession.ninebotWriteUUID],
            readCharacteristicUUIDs: [NinebotTelemetrySession.deviceNameUUID],
            gattSettleDelaySeconds: 0.35,
            requiresUnfilteredForegroundScan: true
        )

        let session: any BLELinkSessionProtocol
        do {
            session = try activeBroker.openSession(
                slot: .vehicleHead,
                profile: linkProfile,
                permission: .explicitUserPairing,
                guardPolicy: NinebotCommandPolicy.pairingSession
            )
        } catch {
            await releaseAndAwaitIfEpoch(epoch)
            throw error
        }

        let connectTaskOrNil: Task<Void, Error>? = await withCheckedContinuation { (cont: CheckedContinuation<Task<Void, Error>?, Never>) in
            bleQueue.async { [weak self] in
                guard let self, !self.released, self.sessionEpoch == epoch else {
                    activeBroker.invalidateSession(session, for: .vehicleHead)
                    cont.resume(returning: nil)
                    return
                }
                self.linkSession = session
                session.onValueReceived = { [weak self] charUUID, data in
                    guard let self else { return }
                    self.bleQueue.async { [weak self] in
                        guard let self, self.sessionEpoch == epoch else { return }
                        self.handleValueReceivedOnQueue(charUUID: charUUID, data: data)
                    }
                }
                session.onCharacteristicsDiscovered = { [weak self] chars in
                    guard let self else { return }
                    self.bleQueue.async { [weak self] in
                        guard let self, self.sessionEpoch == epoch else { return }
                        self.updateAvailableChannelsOnQueue(chars)
                    }
                }
                let task = Task {
                    try await session.connect(peripheralID: deviceID)
                }
                self.stateLock.withLock {
                    self.activeConnectTask?.cancel()
                    self.activeConnectTask = task
                }
                cont.resume(returning: task)
            }
        }
        guard let connectTask = connectTaskOrNil else {
            await releaseAndAwaitIfEpoch(epoch)
            activeBroker.invalidateSession(session, for: .vehicleHead)
            throw NinebotEnc2Error.message("配对会话已重置")
        }

        do {
            try await withTaskCancellationHandler {
                try await connectTask.value
            } onCancel: {
                connectTask.cancel()
            }
        } catch {
            stateLock.withLock {
                if activeConnectTask == connectTask {
                    activeConnectTask = nil
                }
            }
            await releaseAndAwaitIfEpoch(epoch)
            activeBroker.invalidateSession(session, for: .vehicleHead)
            throw error
        }

        let stillValidAfterConnect: Bool = await withCheckedContinuation { cont in
            bleQueue.async { [weak self] in
                guard let self else {
                    cont.resume(returning: false)
                    return
                }
                self.stateLock.withLock {
                    if self.activeConnectTask == connectTask {
                        self.activeConnectTask = nil
                    }
                }
                guard !self.released, self.sessionEpoch == epoch else {
                    cont.resume(returning: false)
                    return
                }
                cont.resume(returning: true)
            }
        }
        guard stillValidAfterConnect else {
            await releaseAndAwaitIfEpoch(epoch)
            activeBroker.invalidateSession(session, for: .vehicleHead)
            throw NinebotEnc2Error.message("配对会话已重置")
        }

        // Wait briefly for GATT discovery if not already populated
        do {
            let deadline = Date().addingTimeInterval(3.0)
            while Date() < deadline {
                let status: (ready: Bool, stale: Bool) = await withCheckedContinuation { cont in
                    bleQueue.async { [weak self] in
                        guard let self, !self.released, self.sessionEpoch == epoch else {
                            cont.resume(returning: (false, true))
                            return
                        }
                        self.updateAvailableChannelsOnQueue(session.discoveredCharacteristics)
                        cont.resume(returning: (!self.availableChannels.isEmpty, false))
                    }
                }
                if status.stale {
                    await releaseAndAwaitIfEpoch(epoch)
                    activeBroker.invalidateSession(session, for: .vehicleHead)
                    throw NinebotEnc2Error.message("配对会话已重置")
                }
                if status.ready { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
        } catch {
            await releaseAndAwaitIfEpoch(epoch)
            activeBroker.invalidateSession(session, for: .vehicleHead)
            throw error
        }

        let channels = availableChannels
        guard !channels.isEmpty else {
            await releaseAndAwaitIfEpoch(epoch)
            activeBroker.invalidateSession(session, for: .vehicleHead)
            throw NinebotEnc2Error.message("未发现九号 NUS 读写特征")
        }

        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            bleQueue.async { [weak self] in
                guard let self, !self.released, self.sessionEpoch == epoch else { cont.resume(); return }
                if !channels.contains(self.cachedChannel), let first = channels.first {
                    self.cachedChannel = first
                    self.stateLock.withLock { self._activeChannel = first }
                }
                session.setNotifyEnabled(true, characteristicUUID: self.cachedChannel.notifyCharacteristicUUID)
                if session.discoveredCharacteristics.values.joined().contains(where: { Self.normalizeUUID($0) == NinebotTelemetrySession.deviceNameUUID }) {
                    session.readValue(characteristicUUID: NinebotTelemetrySession.deviceNameUUID)
                }
                cont.resume()
            }
        }
    }

    private func releaseAndAwaitIfEpoch(_ epoch: UInt64) async {
        let task = stateLock.withLock { activeConnectTask }
        task?.cancel()
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            bleQueue.async { [weak self] in
                guard let self else {
                    cont.resume()
                    return
                }
                if self.sessionEpoch == epoch {
                    self.sessionEpoch &+= 1
                    self.releaseLinkOnQueue()
                }
                cont.resume()
            }
        }
    }

    /// Immediately disconnects the pairing BLE session and releases the broker device lease.
    public func release() {
        let task = stateLock.withLock { () -> Task<Void, Error>? in
            _released = true
            let t = activeConnectTask
            activeConnectTask = nil
            return t
        }
        task?.cancel()
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.sessionEpoch &+= 1
            self.releaseLinkOnQueue()
        }
    }

    // MARK: - Probe, Verify, and Isolated 0x5C Pairing

    public func probePrecomm(
        key1: String,
        channel: NinebotNUSChannel? = nil,
        bleBoardAddr: UInt8? = nil,
        advSNLen: Int? = nil,
        timeout: TimeInterval = 6.0
    ) async throws -> (authParam: Data, sn: Data, channel: NinebotNUSChannel) {
        try await runPrecommInternal(
            key1: key1,
            preferredChannel: channel,
            bleBoardAddr: bleBoardAddr,
            advSNLen: advSNLen,
            timeout: timeout
        )
    }

    public func autoProbeAll(extraKey1: String, advSNLen: Int? = nil) async -> AutoProbeHit? {
        let channels = availableChannels
        guard !channels.isEmpty else { return nil }

        var candidates = nameCandidates
        let trimmed = extraKey1.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            candidates.removeAll { $0 == trimmed }
            candidates.insert(trimmed, at: 0)
        }
        candidates.append("")

        for ch in channels {
            for name in candidates {
                if let res = try? await runPrecommInternal(
                    key1: name,
                    preferredChannel: ch,
                    bleBoardAddr: 0x04,
                    advSNLen: advSNLen,
                    timeout: 2.8
                ) {
                    lockWinningChannel(res.channel, board: 0x04)
                    return AutoProbeHit(key1: name, channel: res.channel, bleBoardAddr: 0x04, authParam: res.authParam, sn: res.sn)
                }
            }
        }

        let primary = candidates.first ?? ""
        for ch in channels {
            if let res = try? await runPrecommInternal(
                key1: primary,
                preferredChannel: ch,
                bleBoardAddr: 0x21,
                advSNLen: advSNLen,
                timeout: 2.8
            ) {
                lockWinningChannel(res.channel, board: 0x21)
                return AutoProbeHit(key1: primary, channel: res.channel, bleBoardAddr: 0x21, authParam: res.authParam, sn: res.sn)
            }
        }
        return nil
    }

    public func verifyPassword(
        profileID: UUID? = nil,
        key1: String,
        pwd: Data,
        channel: NinebotNUSChannel? = nil,
        bleBoardAddr: UInt8? = nil,
        advSNLen: Int? = nil,
        secretStore: (any SecretStoreProtocol)? = nil
    ) async throws -> HandshakeStepResult {
        guard pwd.count == 16 else {
            throw NinebotEnc2Error.message("密码必须为 16 字节（32 位 hex）")
        }
        let pwdHex = NinebotHex.encode(pwd)
        logger?.registerSecret(pwdHex)

        let pre = try await runPrecommInternal(
            key1: key1,
            preferredChannel: channel,
            bleBoardAddr: bleBoardAddr,
            advSNLen: advSNLen,
            timeout: 8.0
        )
        let board = bleBoardAddr ?? activeBLEBoardAddr
        try? await Task.sleep(nanoseconds: 60_000_000)

        let resp5D = try await sendAuth0x5DWithRetry(
            board: board,
            sn: pre.sn,
            pwd: pwd,
            authParam: pre.authParam,
            channel: pre.channel,
            logLabel: "AUTH 0x5D"
        )
        let ok = (resp5D.frame.cmd == 0x5D && resp5D.frame.idx == 1)
        if ok, let profileID, let store = secretStore ?? self.secretStore {
            let credential = NinebotCredential(
                snHex: NinebotHex.encode(pre.sn),
                pwdHex: pwdHex,
                btName: key1,
                authParamHex: NinebotHex.encode(pre.authParam),
                ident: "",
                advVersion: nil,
                model: nil,
                peripheralUUID: leasedPeripheralID?.uuidString ?? "",
                nusChannel: resp5D.channel,
                bleBoardAddr: board,
                createdAt: Date()
            )
            try NinebotCredentialStorage.save(credential, profileID: profileID, secretStore: store)
        }
        return HandshakeStepResult(
            authParam: pre.authParam,
            sn: pre.sn,
            ok: ok,
            idx: resp5D.frame.idx,
            key1: key1,
            channel: resp5D.channel,
            bleBoardAddr: board
        )
    }

    /// Guided `0x5C` pairing flow requiring explicit `userConfirmed == true` secondary confirmation.
    /// Persists the verified credential via `SecretStoreProtocol` and immediately releases the BLE lease/session.
    public func pairNewPassword(
        profileID: UUID,
        key1: String,
        newPwd: Data,
        channel: NinebotNUSChannel? = nil,
        bleBoardAddr: UInt8? = nil,
        advSNLen: Int? = nil,
        userConfirmed: Bool,
        secretStore: (any SecretStoreProtocol)? = nil,
        logger: (any RideLoggerProtocol)? = nil,
        pollIntervalSeconds: TimeInterval = 2.0,
        overallTimeoutSeconds: TimeInterval = 65.0,
        onReadyForPButton: @escaping @Sendable () async -> Void
    ) async throws -> HandshakeStepResult {
        guard userConfirmed else {
            throw NinebotEnc2Error.message("0x5C 配对修改车端密码必须经过用户二次确认")
        }
        guard newPwd.count == 16 else {
            throw NinebotEnc2Error.message("新密码必须为 16 字节")
        }

        let activeLogger = logger ?? self.logger
        let newPwdHex = NinebotHex.encode(newPwd)
        activeLogger?.registerSecret(newPwdHex)

        defer {
            release()
        }

        let pre = try await runPrecommInternal(
            key1: key1,
            preferredChannel: channel,
            bleBoardAddr: bleBoardAddr,
            advSNLen: advSNLen,
            timeout: 8.0
        )
        let board = bleBoardAddr ?? activeBLEBoardAddr
        let trimmed = key1.trimmingCharacters(in: .whitespacesAndNewlines)
        let key1Data: Data? = trimmed.isEmpty ? nil : Data(trimmed.utf8.suffix(16))

        try? await Task.sleep(nanoseconds: 60_000_000)

        var sawReady = false
        var acked = false
        var ackWaitRetries = 0
        var attempt = 0
        var deadline = Date().addingTimeInterval(overallTimeoutSeconds)
        let effectivePollInterval = max(0.05, pollIntervalSeconds)

        emitLog("开始 0x5C 配对轮询（请等待提示后再短按车上 P 键）…")

        while Date() < deadline && !acked {
            attempt += 1
            let roundStart = Date()
            try await sendEncryptedPairingFrame(
                frame: NinebotEnc2Frame(dst: board, cmd: 0x5C, idx: 0, payload: newPwd),
                channel: pre.channel,
                setKeyFirst: key1Data,
                setKeySecond: pre.authParam,
                logLabel: "SET_PWD 0x5C (#\(attempt))"
            )

            let nextSendAt = min(deadline, roundStart.addingTimeInterval(effectivePollInterval))
            var receivedThisRound = false

            while Date() < nextSendAt && !acked {
                let waitSec = max(0.02, nextSendAt.timeIntervalSinceNow)
                guard let r = try await receiveDecryptedOptional(
                    timeout: waitSec,
                    expectedCmd: 0x5C,
                    detectPrematurePButton: !sawReady
                ) else {
                    break
                }
                receivedThisRound = true
                if r.frame.idx == 1 {
                    acked = true
                    emitLog("车端已确认 SET_PWD (0x5C idx=1)，进入 0x5D 验证")
                    break
                } else if r.frame.idx == 0 {
                    if !sawReady {
                        sawReady = true
                        ackWaitRetries = 0
                        deadline = Date().addingTimeInterval(overallTimeoutSeconds)
                        emitLog("车机已进入配对状态 (0x5C idx=0) → 请短按 P 键确认")
                        await onReadyForPButton()
                    }
                }
            }

            if !acked && !sawReady && !receivedThisRound {
                ackWaitRetries += 1
                if ackWaitRetries >= 8 {
                    throw NinebotEnc2Error.message("连续 8 次 0x5C 未收到车机就绪回包（请关闭官方九号出行后重试）")
                }
            }
        }

        guard acked else {
            return HandshakeStepResult(
                authParam: pre.authParam,
                sn: pre.sn,
                ok: false,
                idx: 0,
                key1: key1,
                channel: pre.channel,
                bleBoardAddr: board
            )
        }

        try? await Task.sleep(nanoseconds: 60_000_000)

        let resp5D = try await sendAuth0x5DWithRetry(
            board: board,
            sn: pre.sn,
            pwd: newPwd,
            authParam: pre.authParam,
            channel: pre.channel,
            logLabel: "AUTH 0x5D (配对后验证)"
        )
        let ok = (resp5D.frame.cmd == 0x5D && resp5D.frame.idx == 1)

        if ok, let store = secretStore ?? self.secretStore {
            let credential = NinebotCredential(
                snHex: NinebotHex.encode(pre.sn),
                pwdHex: newPwdHex,
                btName: key1,
                authParamHex: NinebotHex.encode(pre.authParam),
                ident: "",
                advVersion: nil,
                model: nil,
                peripheralUUID: leasedPeripheralID?.uuidString ?? "",
                nusChannel: resp5D.channel,
                bleBoardAddr: board,
                createdAt: Date()
            )
            try NinebotCredentialStorage.save(credential, profileID: profileID, secretStore: store)
            emitLog("九号 Enc2 凭证已写入安全存储并释放配对会话")
        }

        return HandshakeStepResult(
            authParam: pre.authParam,
            sn: pre.sn,
            ok: ok,
            idx: resp5D.frame.idx,
            key1: key1,
            channel: resp5D.channel,
            bleBoardAddr: board
        )
    }

    // MARK: - Legacy JSON Import / Export & Key Generation

    public static func generateRandomPasswordHex() -> String {
        var generator = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: 16)
        for index in bytes.indices {
            bytes[index] = UInt8.random(in: 0...UInt8.max, using: &generator)
        }
        return NinebotHex.encode(Data(bytes))
    }

    @discardableResult
    public static func importCredentialJSON(
        _ rawJSON: String,
        profileID: UUID,
        secretStore: any SecretStoreProtocol,
        logger: (any RideLoggerProtocol)? = nil
    ) throws -> NinebotCredential {
        guard let credential = NinebotCredential.parseJSON(rawJSON), credential.isValid else {
            throw NinebotEnc2Error.message("JSON 凭证格式无效或缺少合法 16 字节 pwd")
        }
        if !credential.pwdHex.isEmpty { logger?.registerSecret(credential.pwdHex) }
        if !credential.snHex.isEmpty { logger?.registerSecret(credential.snHex) }
        if !credential.authParamHex.isEmpty { logger?.registerSecret(credential.authParamHex) }
        try NinebotCredentialStorage.save(credential, profileID: profileID, secretStore: secretStore)
        return credential
    }

    public static func exportCredentialJSON(
        profileID: UUID,
        secretStore: any SecretStoreProtocol
    ) -> CredentialLoadResult<String> {
        switch NinebotCredentialStorage.load(profileID: profileID, secretStore: secretStore) {
        case .notConfigured:
            return .notConfigured
        case .corrupted(let reason):
            return .corrupted(reason: reason)
        case .loaded(let credential):
            return .loaded(credential.exportJSON)
        }
    }

    public static func loadCredential(
        profileID: UUID,
        secretStore: any SecretStoreProtocol
    ) -> CredentialLoadResult<NinebotCredential> {
        NinebotCredentialStorage.load(profileID: profileID, secretStore: secretStore)
    }

    public static func clearCredential(
        profileID: UUID,
        secretStore: any SecretStoreProtocol
    ) throws {
        try NinebotCredentialStorage.delete(profileID: profileID, secretStore: secretStore)
    }

    // MARK: - Internal Handshake Helpers

    private func runPrecommInternal(
        key1: String,
        preferredChannel: NinebotNUSChannel?,
        bleBoardAddr: UInt8?,
        advSNLen: Int?,
        timeout: TimeInterval
    ) async throws -> (authParam: Data, sn: Data, channel: NinebotNUSChannel) {
        let trimmed = key1.trimmingCharacters(in: .whitespacesAndNewlines)
        let key1Data: Data? = trimmed.isEmpty ? nil : Data(trimmed.utf8.suffix(16))

        let usedChannel: NinebotNUSChannel = try await withCheckedThrowingContinuation { cont in
            bleQueue.async { [weak self] in
                guard let self, !self.released, let session = self.linkSession else {
                    cont.resume(throwing: NinebotEnc2Error.message("九号蓝牙未连接"))
                    return
                }
                let available = self.availableChannels
                let chosen: NinebotNUSChannel
                if let pref = preferredChannel, available.contains(pref) {
                    chosen = pref
                } else if available.contains(self.cachedChannel) {
                    chosen = self.cachedChannel
                } else if let first = available.first {
                    chosen = first
                } else {
                    cont.resume(throwing: NinebotEnc2Error.message("九号蓝牙写特征未就绪"))
                    return
                }

                session.setNotifyEnabled(true, characteristicUUID: chosen.notifyCharacteristicUUID)
                let dstAddr = bleBoardAddr ?? self.cachedBoardAddr
                self.inbox.removeAll()
                self.rawBytesReceived = 0
                self.nordicAssembler.reset()
                self.ninebotAssembler.reset()
                self.cipher.reset()
                self.cipher.setKey(key1Data, nil)

                let frame5B = NinebotEnc2Frame(dst: dstAddr, cmd: 0x5B)
                do {
                    try self.writeValidatedPairingFrameOnQueue(frame5B, session: session, channel: chosen)
                    self.emitLog("TX 0x5B [\(chosen.shortTag)] dst=\(NinebotHex.byte(dstAddr))")
                    cont.resume(returning: chosen)
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }

        let resp: (frame: NinebotEnc2Frame, channel: NinebotNUSChannel)
        if timeout >= 5.0 {
            if let first = try await receiveDecryptedOptional(timeout: 2.8, expectedCmd: 0x5B) {
                resp = first
            } else {
                let dstAddr = bleBoardAddr ?? activeBLEBoardAddr
                try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                    bleQueue.async { [weak self] in
                        guard let self, !self.released, let session = self.linkSession else {
                            cont.resume(throwing: NinebotEnc2Error.message("九号蓝牙通道已断开"))
                            return
                        }
                        do {
                            try self.writeValidatedPairingFrameOnQueue(NinebotEnc2Frame(dst: dstAddr, cmd: 0x5B), session: session, channel: usedChannel)
                            self.emitLog("TX 0x5B (重试 #2) [\(usedChannel.shortTag)]")
                            cont.resume()
                        } catch {
                            cont.resume(throwing: error)
                        }
                    }
                }
                guard let second = try await receiveDecryptedOptional(timeout: max(2.0, timeout - 2.8), expectedCmd: 0x5B) else {
                    throw NinebotEnc2Error.message("等待 0x5B 回包超时")
                }
                resp = second
            }
        } else {
            guard let first = try await receiveDecryptedOptional(timeout: timeout, expectedCmd: 0x5B) else {
                throw NinebotEnc2Error.message("等待 0x5B 回包超时")
            }
            resp = first
        }

        guard resp.frame.cmd == 0x5B else {
            throw NinebotEnc2Error.message("期望 0x5B 回包，收到 \(NinebotHex.byte(resp.frame.cmd))")
        }
        let payloadBytes = Array(resp.frame.payload)
        guard payloadBytes.count >= 17 else {
            throw NinebotEnc2Error.message("0x5B 回包长度不足 (\(payloadBytes.count)B)")
        }

        let auth = Data(payloadBytes.prefix(16))
        let rawSN = Data(payloadBytes.dropFirst(16))
        let sn: Data
        if let n = advSNLen, n > 0, n <= rawSN.count {
            sn = Data(Array(rawSN).prefix(n))
        } else {
            sn = rawSN
        }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            bleQueue.async { [weak self] in
                guard let self else { cont.resume(); return }
                do {
                    try self.cipher.setAuth(auth)
                    self.cipher.startSerial()
                    self.logger?.registerSecret(NinebotHex.encode(auth))
                    self.logger?.registerSecret(NinebotHex.encode(sn))
                    self.emitLog("RX 0x5B [\(resp.channel.shortTag)] 握手就绪 (\(sn.count)B)")
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
        return (auth, sn, resp.channel)
    }

    private func sendAuth0x5DWithRetry(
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
            try await sendEncryptedPairingFrame(
                frame: NinebotEnc2Frame(dst: board, cmd: 0x5D, idx: 0, payload: sn),
                channel: channel,
                setKeyFirst: pwd,
                setKeySecond: authParam,
                logLabel: label
            )
            if let resp = try await receiveDecryptedOptional(timeout: 3.0, expectedCmd: 0x5D) {
                return resp
            }
        }
        throw NinebotEnc2Error.message("等待 0x5D 认证回包超时（已重试 \(maxAttempts) 次）")
    }

    private func sendEncryptedPairingFrame(
        frame: NinebotEnc2Frame,
        channel: NinebotNUSChannel,
        setKeyFirst: Data?,
        setKeySecond: Data?,
        logLabel: String
    ) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            bleQueue.async { [weak self] in
                guard let self, !self.released, let session = self.linkSession else {
                    cont.resume(throwing: NinebotEnc2Error.message("九号蓝牙通道已断开"))
                    return
                }
                self.cipher.setKey(setKeyFirst, setKeySecond)
                do {
                    let serial = try self.writeValidatedPairingFrameOnQueue(frame, session: session, channel: channel)
                    self.emitLog("TX \(logLabel) [\(channel.shortTag)] \(frame.label) ctr=\(serial)")
                    cont.resume()
                } catch {
                    cont.resume(throwing: error)
                }
            }
        }
    }

    @discardableResult
    private func writeValidatedPairingFrameOnQueue(
        _ frame: NinebotEnc2Frame,
        session: any BLELinkSessionProtocol,
        channel: NinebotNUSChannel
    ) throws -> UInt32 {
        let plain = frame.encode()
        let result = NinebotCommandPolicy.pairingSession.validateOutbound(plain, permission: .explicitUserPairing)
        guard result.isAllowed else {
            if case .rejected(let reason) = result {
                throw NinebotEnc2Error.message("安全策略拦截配对指令：\(reason)")
            }
            throw NinebotEnc2Error.message("安全策略拦截配对指令")
        }
        let (wire, serial) = try cipher.encrypt(plain)
        try session.write(wire, auditFrame: plain, to: channel.writeCharacteristicUUID)
        return serial
    }

    private func receiveDecryptedOptional(
        timeout: TimeInterval,
        expectedCmd: UInt8? = nil,
        detectPrematurePButton: Bool = false,
        maxDecryptErrors: Int = 8
    ) async throws -> (frame: NinebotEnc2Frame, channel: NinebotNUSChannel)? {
        let deadline = Date().addingTimeInterval(timeout)
        var decryptErrors = 0

        enum PopOutcome: Sendable {
            case empty
            case matched(NinebotEnc2Frame, NinebotNUSChannel)
            case skipped
            case decryptFailed(error: Error, prematurePButton: Bool)
            case fatal(Error)
        }

        while Date() < deadline {
            let outcome: PopOutcome = await withCheckedContinuation { cont in
                bleQueue.async { [weak self] in
                    guard let self, !self.released else {
                        cont.resume(returning: .fatal(NinebotEnc2Error.message("配对会话已释放")))
                        return
                    }
                    guard !self.inbox.isEmpty else {
                        cont.resume(returning: .empty)
                        return
                    }
                    let item = self.inbox.removeFirst()
                    do {
                        let (plain, _) = try self.cipher.decrypt(item.wire)
                        let frame = try NinebotEnc2Frame.decode(plain)
                        if let expectedCmd, frame.cmd != expectedCmd {
                            cont.resume(returning: .skipped)
                            return
                        }
                        cont.resume(returning: .matched(frame, item.channel))
                    } catch {
                        let wireBytes = Array(item.wire)
                        let wireSerial: UInt16 = wireBytes.count >= 2
                            ? (UInt16(wireBytes[wireBytes.count - 2]) << 8 | UInt16(wireBytes[wireBytes.count - 1]))
                            : 0
                        let premature = detectPrematurePButton && wireBytes.count == 13 && wireSerial == 2
                        cont.resume(returning: .decryptFailed(error: error, prematurePButton: premature))
                    }
                }
            }
            switch outcome {
            case .matched(let frame, let ch):
                return (frame, ch)
            case .fatal(let err):
                throw err
            case .decryptFailed(let error, let premature):
                if premature {
                    throw NinebotEnc2Error.message("检测到提前按了 P 键导致旧会话包，请等提示就绪后再按 P 键重试")
                }
                decryptErrors += 1
                if decryptErrors >= maxDecryptErrors {
                    throw error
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

    private func handleValueReceivedOnQueue(charUUID: String, data: Data) {
        guard !released, !data.isEmpty else { return }
        let norm = Self.normalizeUUID(charUUID)
        if norm == NinebotTelemetrySession.deviceNameUUID {
            if let name = String(data: data, encoding: .utf8), !name.isEmpty {
                cachedGattName = name
                stateLock.withLock { _gattDeviceName = name }
            }
            return
        }

        let channel: NinebotNUSChannel
        let assembler: NinebotEnc2Assembler
        if norm == NinebotTelemetrySession.nordicNotifyUUID {
            channel = .nordic
            assembler = nordicAssembler
        } else if norm == NinebotTelemetrySession.ninebotNotifyUUID {
            channel = .ninebot
            assembler = ninebotAssembler
        } else {
            return
        }

        rawBytesReceived += data.count
        for wire in assembler.feed(data) {
            inbox.append((channel: channel, wire: wire))
        }
    }

    private func updateAvailableChannelsOnQueue(_ chars: [String: [String]]) {
        let allChars = Set(chars.values.joined().map(Self.normalizeUUID))
        var channels: [NinebotNUSChannel] = []
        if allChars.contains(NinebotTelemetrySession.nordicWriteUUID) && allChars.contains(NinebotTelemetrySession.nordicNotifyUUID) {
            channels.append(.nordic)
        }
        if allChars.contains(NinebotTelemetrySession.ninebotWriteUUID) && allChars.contains(NinebotTelemetrySession.ninebotNotifyUUID) {
            channels.append(.ninebot)
        }
        stateLock.withLock { _availableChannels = channels }
    }

    private func lockWinningChannel(_ channel: NinebotNUSChannel, board: UInt8) {
        bleQueue.async { [weak self] in
            guard let self else { return }
            self.cachedChannel = channel
            self.cachedBoardAddr = board
            self.stateLock.withLock {
                self._activeChannel = channel
                self._activeBLEBoardAddr = board
            }
        }
    }

    private func releaseLinkOnQueue() {
        let task = stateLock.withLock { () -> Task<Void, Error>? in
            let t = activeConnectTask
            activeConnectTask = nil
            return t
        }
        task?.cancel()
        inbox.removeAll()
        nordicAssembler.reset()
        ninebotAssembler.reset()
        cipher.reset()
        if let s = linkSession {
            s.onValueReceived = nil
            s.onCharacteristicsDiscovered = nil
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
        stateLock.withLock { _availableChannels = [] }
    }

    private func emitLog(_ message: String) {
        let safe = logger?.redact(message) ?? message
        logger?.log(safe, category: "NB-PAIR")
        let cb = stateLock.withLock { _onLog }
        cb?(safe)
    }

    private static func normalizeUUID(_ raw: String) -> String {
        let upper = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        if upper.count == 4 {
            return "0000\(upper)-0000-1000-8000-00805F9B34FB"
        }
        return upper
    }
}
