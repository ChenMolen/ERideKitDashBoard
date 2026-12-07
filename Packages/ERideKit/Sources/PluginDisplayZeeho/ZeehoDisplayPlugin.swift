// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room Zeeho PXC Slot 2 (`DisplayOutputPort`) pull-driven projection plugin.

import ERideDomain
import Foundation

/// Slot 2 (`DisplayOutputPort`) pull-driven PXC display projection plugin for Zeeho / CFMoto dashboards.
public final class ZeehoDisplayPlugin: DisplayOutputPort, @unchecked Sendable {
    public static let pluginID = "display.zeeho_pxc"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .displayOutput,
        displayName: "极核 PXC 仪表投屏",
        summary: "支持 UDP 10930 发现、反向 TCP 10922/10711/10710 拉流与 H.264/JPEG 编码",
        supportsBLEScanning: false,
        supportsDedicatedSettingsSheet: false
    )

    public let pluginID: String = ZeehoDisplayPlugin.pluginID
    public let displayName: String = "极核 PXC 仪表投屏"
    public let deliveryMode: DisplayDeliveryMode = .pullDriven

    private let stateLock = NSLock()
    private let queue = DispatchQueue(label: "com.eridekit.display.zeeho_pxc", qos: .userInitiated)
    private let identityManager: ZeehoPXCIdentityManager
    private weak var logger: (any RideLoggerProtocol)?

    private var _config: ZeehoDisplayConfig
    private var _configuredScreenProfile: DashScreenProfile
    private var _currentScreenProfile: DashScreenProfile
    private var _hasNegotiatedScreenProfile: Bool = false
    private var _currentStats = DisplayStats()
    private var _acceptsVideoFrames: Bool = false
    private var _sessionEpoch: UInt64 = 0
    private var _listeningPorts: (stream: UInt16, auxControl: UInt16, auxStatus: UInt16)?

    private var _onStatsChanged: (@Sendable (DisplayStats) -> Void)?
    private var _onScreenProfileChanged: (@Sendable (DashScreenProfile) -> Void)?
    private var _onDemandChanged: (@Sendable (Bool) -> Void)?
    private var _onPullFrameRequested: (@Sendable () -> DisplayFrame?)?
    private var _onLog: (@Sendable (String) -> Void)?

    // Accessed ONLY on `queue`, closed asynchronously in `deinit`.
    private var session: StreamingSession?
    // Guarded by `stateLock` for synchronous listener teardown in `stop()`/`start()`/`deinit` (zero `queue.sync`).
    private var _activeSessionRef: StreamingSession?

    public var currentScreenProfile: DashScreenProfile {
        stateLock.withLock { _currentScreenProfile }
    }

    public var configuredScreenProfile: DashScreenProfile {
        stateLock.withLock { _configuredScreenProfile }
    }

    public var hasNegotiatedScreenProfile: Bool {
        stateLock.withLock { _hasNegotiatedScreenProfile }
    }

    public var acceptsVideoFrames: Bool {
        stateLock.withLock { _acceptsVideoFrames }
    }

    public var currentStats: DisplayStats {
        stateLock.withLock { _currentStats }
    }

    public var currentConfig: ZeehoDisplayConfig {
        stateLock.withLock { _config }
    }

    public var listeningPorts: (stream: UInt16, auxControl: UInt16, auxStatus: UInt16)? {
        stateLock.withLock { _listeningPorts }
    }

    public var onStatsChanged: (@Sendable (DisplayStats) -> Void)? {
        get { stateLock.withLock { _onStatsChanged } }
        set { stateLock.withLock { _onStatsChanged = newValue } }
    }

    public var onScreenProfileChanged: (@Sendable (DashScreenProfile) -> Void)? {
        get { stateLock.withLock { _onScreenProfileChanged } }
        set { stateLock.withLock { _onScreenProfileChanged = newValue } }
    }

    public var onDemandChanged: (@Sendable (Bool) -> Void)? {
        get { stateLock.withLock { _onDemandChanged } }
        set { stateLock.withLock { _onDemandChanged = newValue } }
    }

    public var onPullFrameRequested: (@Sendable () -> DisplayFrame?)? {
        get { stateLock.withLock { _onPullFrameRequested } }
        set { stateLock.withLock { _onPullFrameRequested = newValue } }
    }

    public var onLog: (@Sendable (String) -> Void)? {
        get { stateLock.withLock { _onLog } }
        set { stateLock.withLock { _onLog = newValue } }
    }

    public init(
        config: ZeehoDisplayConfig = ZeehoDisplayConfig(),
        profileID: UUID? = nil,
        secretStore: (any SecretStoreProtocol)? = nil,
        logger: (any RideLoggerProtocol)? = nil
    ) {
        self._config = config
        let initialConfiguredProfile = config.resolvedScreenProfile
        self._configuredScreenProfile = initialConfiguredProfile
        self._currentScreenProfile = initialConfiguredProfile
        self.logger = logger
        self.identityManager = ZeehoPXCIdentityManager(
            profileID: profileID,
            pluginID: ZeehoDisplayPlugin.pluginID,
            secretStore: secretStore,
            logger: logger
        )
    }

    deinit {
        let activeRef: StreamingSession? = stateLock.withLock {
            _sessionEpoch &+= 1
            _acceptsVideoFrames = false
            _listeningPorts = nil
            let ref = _activeSessionRef
            _activeSessionRef = nil
            return ref
        }
        activeRef?.closeListenersImmediately()
        let activeSession = session
        queue.async {
            activeSession?.close()
        }
    }

    // MARK: - Network Matching & UDP 10930 Reachability Probe

    public static func suggestedTargetIP(for ctx: LocalNetworkContext) -> String? {
        let candidates = ([ctx.preferredLocalIP].compactMap { $0 }) + ctx.allIPv4Addresses
        for ip in candidates {
            guard LocalNetworkContext.isValidIPv4(ip) else { continue }
            // Strictly exclude Ninebot-exclusive subnets.
            if ip.hasPrefix("192.168.169.") || ip.hasPrefix("192.168.49.") {
                continue
            }
            if ip.hasPrefix("192.168.") || ip.hasPrefix("172.20.10.") {
                let parts = ip.split(separator: ".")
                if parts.count == 4 {
                    return "\(parts[0]).\(parts[1]).\(parts[2]).1"
                }
            }
        }
        return nil
    }

    static func resolvedTargetIP(
        configTargetIP: String?,
        localIP: String,
        cfg: ZeehoDisplayConfig,
        context: LocalNetworkContext?
    ) -> String {
        let trimmedTarget = configTargetIP?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if !trimmedTarget.isEmpty,
           LocalNetworkContext.isValidIPv4(trimmedTarget),
           !(trimmedTarget == localIP && localIP != "127.0.0.1") {
            return trimmedTarget
        }
        if let override = cfg.targetIPOverride {
            return override
        }
        if let context, let suggested = suggestedTargetIP(for: context) {
            return suggested
        }
        return ""
    }

    public func matchesNetworkContext(_ ctx: LocalNetworkContext) -> Bool {
        Self.suggestedTargetIP(for: ctx) != nil
    }

    public func probeReachability(context: LocalNetworkContext, config: DisplayStartConfig?) async -> Bool {
        let cfg = currentConfig
        let rawLocal = config?.localIP.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let localIP = rawLocal.isEmpty ? (context.preferredLocalIP ?? "") : rawLocal
        let targetIP = Self.resolvedTargetIP(
            configTargetIP: config?.targetIP,
            localIP: localIP,
            cfg: cfg,
            context: context
        )
        guard LocalNetworkContext.isValidIPv4(localIP), LocalNetworkContext.isValidIPv4(targetIP) else {
            return false
        }

        let socket: ZeehoUDPSocket
        do {
            socket = try ZeehoUDPSocket(
                localIP: localIP,
                localPort: 0,
                remoteIP: targetIP,
                remotePort: cfg.probePort,
                allowReusePort: config?.allowReusePort ?? cfg.allowReusePort
            )
        } catch {
            return false
        }
        defer { socket.close() }

        let nonce = UInt32.random(in: 1...UInt32.max)
        let req = ZeehoProbeRequest(
            flags: 0x01,
            listenStreamPort: cfg.streamPort,
            listenAuxPort: cfg.auxControlPort,
            localIPv4: localIP,
            nonce: nonce
        )
        let packet = ZeehoPXCProtocol.encodeProbeRequest(req)
        do {
            try socket.send(packet)
        } catch {
            return false
        }

        let deadline = ProcessInfo.processInfo.systemUptime + 0.35
        while ProcessInfo.processInfo.systemUptime < deadline {
            if Task.isCancelled { return false }
            if let replyData = try? socket.receive(),
               let frame = try? ZeehoPXCProtocol.decodeFrame(replyData),
               frame.commandID == ZeehoPXCCommandID.probeDiscovery.rawValue,
               let reply = ZeehoPXCProtocol.decodeProbeReply(frame.payload),
               reply.nonce == nonce,
               reply.status == 0 {
                return true
            }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        return false
    }

    // MARK: - DisplayOutputPort Lifecycle

    public func start(config: DisplayStartConfig) {
        let effectiveFPS = max(1, min(60, config.targetFPS))
        let localIP = config.localIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let prevState = stateLock.withLock {
            (
                config: _config,
                configuredProfile: _configuredScreenProfile,
                currentProfile: _currentScreenProfile,
                hasNegotiated: _hasNegotiatedScreenProfile
            )
        }
        var resolvedConfig: ZeehoDisplayConfig
        let decodedFromPluginData: ZeehoDisplayConfig?
        if let data = config.pluginConfigData,
           let decoded = try? JSONDecoder().decode(ZeehoDisplayConfig.self, from: data) {
            decodedFromPluginData = decoded
            resolvedConfig = decoded
        } else {
            decodedFromPluginData = nil
            resolvedConfig = prevState.config
            if !config.screenProfile.id.isEmpty,
               !(prevState.hasNegotiated && config.screenProfile == prevState.currentProfile) {
                resolvedConfig.screenProfileID = config.screenProfile.id
            }
        }
        resolvedConfig.targetFPS = effectiveFPS
        resolvedConfig.idleFrameGateEnabled = config.idleFrameGateEnabled
        resolvedConfig.allowReusePort = config.allowReusePort
        if let sanitizedTarget = ZeehoDisplayConfig.sanitizeIP(config.targetIP),
           !(sanitizedTarget == localIP && localIP != "127.0.0.1") {
            resolvedConfig.targetIPOverride = sanitizedTarget
        }

        let effectiveTargetIP = Self.resolvedTargetIP(
            configTargetIP: config.targetIP,
            localIP: localIP,
            cfg: resolvedConfig,
            context: LocalNetworkContext(wifiIP: localIP.isEmpty ? nil : localIP)
        )

        let nextConfiguredProfile: DashScreenProfile
        let configuredProfileChanged: Bool
        let initialProfile: DashScreenProfile
        if let decoded = decodedFromPluginData {
            nextConfiguredProfile = decoded.resolvedScreenProfile
            configuredProfileChanged = (decoded.screenProfileID != prevState.config.screenProfileID)
                || (nextConfiguredProfile != prevState.configuredProfile)
            if !configuredProfileChanged && prevState.hasNegotiated {
                initialProfile = prevState.currentProfile
            } else {
                initialProfile = nextConfiguredProfile
            }
        } else if config.screenProfile.width >= ZeehoPXCProtocol.minDimension,
                  config.screenProfile.height >= ZeehoPXCProtocol.minDimension {
            if prevState.hasNegotiated && config.screenProfile == prevState.currentProfile {
                nextConfiguredProfile = prevState.configuredProfile
                configuredProfileChanged = false
                initialProfile = prevState.currentProfile
            } else {
                nextConfiguredProfile = config.screenProfile
                configuredProfileChanged = (config.screenProfile != prevState.configuredProfile)
                initialProfile = config.screenProfile
            }
        } else {
            nextConfiguredProfile = resolvedConfig.resolvedScreenProfile
            configuredProfileChanged = (nextConfiguredProfile != prevState.configuredProfile)
            initialProfile = (!configuredProfileChanged && prevState.hasNegotiated)
                ? prevState.currentProfile
                : nextConfiguredProfile
        }

        let epoch: UInt64
        var profileChanged = false
        let profileCB: (@Sendable (DashScreenProfile) -> Void)?
        let demandCB: (@Sendable (Bool) -> Void)?
        let statsCB: (@Sendable (DisplayStats) -> Void)?
        let prevRef: StreamingSession?
        let initialStats = DisplayStats(
            isRunning: false,
            dashboardConnected: false,
            statusMessage: "正在启动 PXC 监听…",
            portConflictDetected: false
        )

        stateLock.lock()
        _sessionEpoch &+= 1
        epoch = _sessionEpoch
        prevRef = _activeSessionRef
        _activeSessionRef = nil
        let shouldEmitDemandFalse = _acceptsVideoFrames
        _config = resolvedConfig
        _configuredScreenProfile = nextConfiguredProfile
        if configuredProfileChanged {
            _hasNegotiatedScreenProfile = false
        }
        if _currentScreenProfile != initialProfile {
            _currentScreenProfile = initialProfile
            profileChanged = true
        }
        _acceptsVideoFrames = false
        _listeningPorts = nil
        _currentStats = initialStats
        profileCB = profileChanged ? _onScreenProfileChanged : nil
        demandCB = shouldEmitDemandFalse ? _onDemandChanged : nil
        statsCB = _onStatsChanged
        stateLock.unlock()

        prevRef?.closeListenersImmediately()

        if isEpochCurrent(epoch) {
            profileCB?(initialProfile)
        }
        if isEpochCurrent(epoch) {
            demandCB?(false)
        }
        if isEpochCurrent(epoch) {
            statsCB?(initialStats)
        }

        let capturedIdentityManager = identityManager
        queue.async { [weak self] in
            guard let self, self.isEpochCurrent(epoch) else { return }
            self.session?.close()
            self.session = nil

            let next = StreamingSession(
                queue: self.queue,
                config: resolvedConfig,
                localIP: localIP,
                targetIP: effectiveTargetIP,
                initialScreenProfile: initialProfile,
                identityManager: capturedIdentityManager,
                onListeningPorts: { [weak self] ports in
                    self?.setListeningPorts(ports, epoch: epoch)
                },
                onScreenProfileChanged: { [weak self] negotiated in
                    self?.publishScreenProfile(negotiated, epoch: epoch)
                },
                onStats: { [weak self] stats, accepts in
                    self?.publishStats(stats, acceptsFrames: accepts, forceDemandEmit: !stats.isRunning, epoch: epoch)
                },
                onPullFrame: { [weak self] in
                    self?.requestPullFrame(epoch: epoch)
                },
                onLog: { [weak self] msg in
                    guard let self, self.isEpochCurrent(epoch) else { return }
                    self.emitLog(msg)
                }
            )
            let registered = self.stateLock.withLock { () -> Bool in
                guard self._sessionEpoch == epoch else { return false }
                self._activeSessionRef = next
                return true
            }
            guard registered else {
                next.close()
                return
            }
            self.session = next
            next.start()
        }
    }

    public func stop() {
        let demandCB: (@Sendable (Bool) -> Void)?
        let statsCB: (@Sendable (DisplayStats) -> Void)?
        let activeRef: StreamingSession?
        let resetStats = DisplayStats()
        let epoch: UInt64

        stateLock.lock()
        _sessionEpoch &+= 1
        epoch = _sessionEpoch
        let shouldEmitDemandFalse = _acceptsVideoFrames || _currentStats.isRunning
        _acceptsVideoFrames = false
        _hasNegotiatedScreenProfile = false
        _listeningPorts = nil
        _currentStats = resetStats
        activeRef = _activeSessionRef
        _activeSessionRef = nil
        demandCB = shouldEmitDemandFalse ? _onDemandChanged : nil
        statsCB = _onStatsChanged
        stateLock.unlock()

        // Close listening sockets synchronously (zero `queue.sync`) so immediate fixed-port restarts avoid EADDRINUSE.
        activeRef?.closeListenersImmediately()

        if isEpochCurrent(epoch) {
            demandCB?(false)
        }
        if isEpochCurrent(epoch) {
            statsCB?(resetStats)
        }

        queue.async { [weak self] in
            guard let self, self.isEpochCurrent(epoch) else { return }
            self.session?.close()
            self.session = nil
        }
    }

    public func updateRuntime(targetFPS: Int, idleFrameGateEnabled: Bool) {
        let clampedFPS = max(1, min(60, targetFPS))
        let epoch: UInt64 = stateLock.withLock {
            _config.targetFPS = clampedFPS
            _config.idleFrameGateEnabled = idleFrameGateEnabled
            return _sessionEpoch
        }
        queue.async { [weak self] in
            guard let self, self.isEpochCurrent(epoch) else { return }
            self.session?.updateRuntime(targetFPS: clampedFPS, idleFrameGateEnabled: idleFrameGateEnabled)
        }
    }

    public func submitFrame(_ frame: DisplayFrame) {
        // Pull-driven plugin: frames are pulled via `onPullFrameRequested` on 0x0072 requests.
        _ = frame
    }

    // MARK: - Lock-Free Callback Dispatch Helpers

    private func isEpochCurrent(_ epoch: UInt64) -> Bool {
        stateLock.withLock { _sessionEpoch == epoch }
    }

    private func setListeningPorts(_ ports: (stream: UInt16, auxControl: UInt16, auxStatus: UInt16)?, epoch: UInt64) {
        stateLock.withLock {
            guard _sessionEpoch == epoch else { return }
            _listeningPorts = ports
        }
    }

    private func publishScreenProfile(_ profile: DashScreenProfile, epoch: UInt64) {
        let cb: (@Sendable (DashScreenProfile) -> Void)? = stateLock.withLock {
            guard _sessionEpoch == epoch else { return nil }
            _hasNegotiatedScreenProfile = true
            guard _currentScreenProfile != profile else { return nil }
            _currentScreenProfile = profile
            return _onScreenProfileChanged
        }
        if let cb, isEpochCurrent(epoch) {
            cb(profile)
        }
    }

    private func publishStats(_ stats: DisplayStats, acceptsFrames: Bool, forceDemandEmit: Bool, epoch: UInt64) {
        let statsCB: (@Sendable (DisplayStats) -> Void)?
        let demandCB: (@Sendable (Bool) -> Void)?

        stateLock.lock()
        guard _sessionEpoch == epoch else {
            stateLock.unlock()
            return
        }
        let prevAccepts = _acceptsVideoFrames
        _acceptsVideoFrames = acceptsFrames
        _currentStats = stats
        statsCB = _onStatsChanged
        if prevAccepts != acceptsFrames || (forceDemandEmit && !acceptsFrames) {
            demandCB = _onDemandChanged
        } else {
            demandCB = nil
        }
        stateLock.unlock()

        // Never invoke callbacks while holding `stateLock`.
        if isEpochCurrent(epoch) {
            statsCB?(stats)
        }
        if isEpochCurrent(epoch) {
            demandCB?(acceptsFrames)
        }
    }

    private func requestPullFrame(epoch: UInt64) -> DisplayFrame? {
        let cb: (@Sendable () -> DisplayFrame?)? = stateLock.withLock {
            guard _sessionEpoch == epoch else { return nil }
            return _onPullFrameRequested
        }
        guard let cb, isEpochCurrent(epoch) else { return nil }
        return cb()
    }

    private func emitLog(_ message: String) {
        let redacted = logger?.redact(message) ?? message
        let cb = stateLock.withLock { _onLog }
        if let cb {
            cb(redacted)
        } else {
            logger?.log(redacted, category: "STREAM")
        }
    }

    // MARK: - Internal Streaming Session (Queue-Isolated)

    private final class StreamingSession: @unchecked Sendable {
        private final class ClientContext {
            let connection: ZeehoTCPConnection
            let assembler = ZeehoPXCFrameAssembler()
            let channelLabel: String

            init(connection: ZeehoTCPConnection, channelLabel: String) {
                self.connection = connection
                self.channelLabel = channelLabel
            }
        }

        private let queue: DispatchQueue
        private var config: ZeehoDisplayConfig
        private let localIP: String
        private let targetIP: String
        private var activeScreenProfile: DashScreenProfile
        private let identityManager: ZeehoPXCIdentityManager
        private let onListeningPorts: @Sendable ((stream: UInt16, auxControl: UInt16, auxStatus: UInt16)?) -> Void
        private let onScreenProfileChanged: @Sendable (DashScreenProfile) -> Void
        private let onStats: @Sendable (DisplayStats, Bool) -> Void
        private let onPullFrame: @Sendable () -> DisplayFrame?
        private let onLog: @Sendable (String) -> Void

        private let videoEncoder = ZeehoVideoEncoder()
        private let listenersLock = NSLock()
        private var closed = false
        private var timer: DispatchSourceTimer?
        private var streamListener: ZeehoTCPListener?
        private var auxControlListener: ZeehoTCPListener?
        private var auxStatusListener: ZeehoTCPListener?
        private var clients: [ClientContext] = []

        private var demandActive = false
        private var authenticated = false
        private var sentFirstKeyframe = false
        private var framesSent: UInt64 = 0
        private var recentSendTimes: [TimeInterval] = []
        private var lastDashboardActivityUptime: TimeInterval = 0
        private var lastStatsPublishUptime: TimeInterval = 0
        private var lastRTTMs: Double?
        private var lastStatusMessage = ""

        init(
            queue: DispatchQueue,
            config: ZeehoDisplayConfig,
            localIP: String,
            targetIP: String,
            initialScreenProfile: DashScreenProfile,
            identityManager: ZeehoPXCIdentityManager,
            onListeningPorts: @escaping @Sendable ((stream: UInt16, auxControl: UInt16, auxStatus: UInt16)?) -> Void,
            onScreenProfileChanged: @escaping @Sendable (DashScreenProfile) -> Void,
            onStats: @escaping @Sendable (DisplayStats, Bool) -> Void,
            onPullFrame: @escaping @Sendable () -> DisplayFrame?,
            onLog: @escaping @Sendable (String) -> Void
        ) {
            self.queue = queue
            self.config = config
            self.localIP = localIP
            self.targetIP = targetIP
            self.activeScreenProfile = initialScreenProfile
            self.identityManager = identityManager
            self.onListeningPorts = onListeningPorts
            self.onScreenProfileChanged = onScreenProfileChanged
            self.onStats = onStats
            self.onPullFrame = onPullFrame
            self.onLog = onLog
        }

        func updateRuntime(targetFPS: Int, idleFrameGateEnabled: Bool) {
            config.targetFPS = max(1, min(60, targetFPS))
            config.idleFrameGateEnabled = idleFrameGateEnabled
        }

        func start() {
            guard !listenersLock.withLock({ closed }) else { return }
            do {
                _ = try? identityManager.loadOrCreateIdentity()

                let sListener = try ZeehoTCPListener(localIP: localIP, port: config.streamPort, allowReusePort: config.allowReusePort)
                guard listenersLock.withLock({
                    guard !closed else { return false }
                    streamListener = sListener
                    return true
                }) else {
                    sListener.close()
                    return
                }

                let cListener = try ZeehoTCPListener(localIP: localIP, port: config.auxControlPort, allowReusePort: config.allowReusePort)
                guard listenersLock.withLock({
                    guard !closed else { return false }
                    auxControlListener = cListener
                    return true
                }) else {
                    cListener.close()
                    closeListenersImmediately()
                    return
                }

                let stListener = try ZeehoTCPListener(localIP: localIP, port: config.auxStatusPort, allowReusePort: config.allowReusePort)
                guard listenersLock.withLock({
                    guard !closed else { return false }
                    auxStatusListener = stListener
                    return true
                }) else {
                    stListener.close()
                    closeListenersImmediately()
                    return
                }

                onListeningPorts((sListener.actualPort, cListener.actualPort, stListener.actualPort))
                onLog("极核 PXC 反向 TCP 监听已就绪（stream:\(sListener.actualPort) aux:\(cListener.actualPort)/\(stListener.actualPort)）")
                sendOptionalProbeAnnouncement(streamPort: sListener.actualPort, auxPort: cListener.actualPort)
                publishStats(status: "等待极核仪表连接…", portConflict: false, force: true)

                guard !listenersLock.withLock({ closed }) else { return }
                let source = DispatchSource.makeTimerSource(queue: queue)
                source.schedule(deadline: .now(), repeating: .milliseconds(10), leeway: .milliseconds(2))
                source.setEventHandler { [weak self] in
                    self?.pollTick()
                }
                timer = source
                source.resume()
            } catch {
                let conflict = (error as? ZeehoSocketError)?.isPortInUse ?? false
                let msg = error.localizedDescription
                onLog("极核 PXC 启动失败：\(msg)")
                close()
                onListeningPorts(nil)
                publishStats(status: msg, portConflict: conflict, force: true)
            }
        }

        private func sendOptionalProbeAnnouncement(streamPort: UInt16, auxPort: UInt16) {
            let effectiveTarget = ZeehoDisplayPlugin.resolvedTargetIP(
                configTargetIP: targetIP,
                localIP: localIP,
                cfg: config,
                context: localIP.isEmpty ? nil : LocalNetworkContext(wifiIP: localIP)
            )
            guard LocalNetworkContext.isValidIPv4(localIP),
                  LocalNetworkContext.isValidIPv4(effectiveTarget) else {
                return
            }
            guard let udp = try? ZeehoUDPSocket(
                localIP: localIP,
                localPort: 0,
                remoteIP: effectiveTarget,
                remotePort: config.probePort,
                allowReusePort: config.allowReusePort
            ) else {
                return
            }
            defer { udp.close() }
            let req = ZeehoProbeRequest(
                flags: 0x01,
                listenStreamPort: streamPort,
                listenAuxPort: auxPort,
                localIPv4: localIP,
                nonce: UInt32.random(in: 1...UInt32.max)
            )
            try? udp.send(ZeehoPXCProtocol.encodeProbeRequest(req))
        }

        private func pollTick() {
            let (sListener, cListener, stListener, isClosed) = listenersLock.withLock {
                (streamListener, auxControlListener, auxStatusListener, closed)
            }
            guard !isClosed else { return }

            acceptPending(from: sListener, label: "stream")
            acceptPending(from: cListener, label: "aux_ctrl")
            acceptPending(from: stListener, label: "aux_status")

            var disconnectedIndices: [Int] = []
            for idx in clients.indices {
                let client = clients[idx]
                do {
                    while !listenersLock.withLock({ closed }) {
                        guard let chunk = try client.connection.readAvailable() else { break }
                        let frames = client.assembler.feed(chunk)
                        for frame in frames {
                            if listenersLock.withLock({ closed }) { break }
                            handleFrame(frame, from: client)
                        }
                    }
                } catch {
                    disconnectedIndices.append(idx)
                }
            }

            if !disconnectedIndices.isEmpty {
                for idx in disconnectedIndices.reversed() {
                    clients[idx].connection.close()
                    clients.remove(at: idx)
                }
                let hasStreamClient = clients.contains { $0.channelLabel == "stream" }
                if clients.isEmpty {
                    demandActive = false
                    authenticated = false
                    publishStats(status: "仪表已断开，等待重连…", portConflict: false, force: true)
                } else if !hasStreamClient && demandActive {
                    demandActive = false
                    publishStats(status: "控制通道已连接，等待视频流…", portConflict: false, force: true)
                }
            }

            let now = ProcessInfo.processInfo.systemUptime
            let hasStreamClient = clients.contains { $0.channelLabel == "stream" }
            let connected = !clients.isEmpty && lastDashboardActivityUptime > 0 && (now - lastDashboardActivityUptime) < 6.0
            let statusText: String
            if connected && hasStreamClient {
                statusText = demandActive ? "极核 PXC 正在按需推流" : "仪表已连接，等待拉帧…"
            } else if connected {
                statusText = "控制通道已连接，等待视频流…"
            } else if !clients.isEmpty {
                statusText = "仪表已连接，等待握手…"
            } else {
                statusText = "等待极核仪表连接…"
            }
            publishStats(status: statusText, portConflict: false, force: false)
        }

        private func acceptPending(from listener: ZeehoTCPListener?, label: String) {
            guard let listener else { return }
            for _ in 0..<4 {
                do {
                    guard let conn = try listener.accept() else { break }
                    clients.append(ClientContext(connection: conn, channelLabel: label))
                    onLog("极核仪表已接入 \(label) 通道")
                } catch {
                    break
                }
            }
        }

        private func handleFrame(_ frame: ZeehoPXCFrame, from client: ClientContext) {
            let now = ProcessInfo.processInfo.systemUptime
            lastDashboardActivityUptime = now

            switch frame.commandID {
            case ZeehoPXCCommandID.authHandshake.rawValue:
                handleAuth(frame.payload, on: client)
            case ZeehoPXCCommandID.capabilityNegotiation.rawValue:
                handleCapability(frame.payload, on: client)
            case ZeehoPXCCommandID.framePull.rawValue:
                handleFramePull(frame.payload, on: client, now: now)
            case ZeehoPXCCommandID.heartbeat.rawValue:
                handleHeartbeat(frame.payload, on: client, now: now)
            default:
                break
            }
        }

        private func handleAuth(_ payload: [UInt8], on client: ClientContext) {
            guard let message = ZeehoPXCProtocol.decodeAuthMessage(payload) else { return }
            switch message {
            case .challenge(let peerKeyDER):
                do {
                    let identity = try identityManager.loadOrCreateIdentity()
                    let peerKey = try ZeehoPXCIdentityManager.importPublicKey(derData: Data(peerKeyDER))
                    let encrypted = try ZeehoPXCIdentityManager.encryptPKCS1(Data(identity.huid.utf8), with: peerKey)
                    let packet = ZeehoPXCProtocol.encodeAuthResponse(encryptedHUID: [UInt8](encrypted))
                    try client.connection.sendAll(packet)
                    authenticated = true
                    onLog("极核 PXC RSA-2048/HUID 鉴权成功")
                } catch {
                    onLog("极核 PXC 鉴权失败：\(error.localizedDescription)")
                }
            case .ack(let status):
                authenticated = (status == 0)
            case .response:
                break
            }
        }

        private func handleCapability(_ payload: [UInt8], on client: ClientContext) {
            guard let cap = ZeehoPXCProtocol.decodeCapability(payload) else {
                onLog("忽略越界 PXC 0x0010 分辨率协商帧")
                return
            }
            let profile = cap.toDashScreenProfile()
            activeScreenProfile = profile
            config.targetFPS = max(1, min(60, cap.maxFPS))
            sentFirstKeyframe = false
            onScreenProfileChanged(profile)
            let ack = ZeehoPXCProtocol.encodeCapability(cap)
            try? client.connection.sendAll(ack)
            onLog("极核 PXC 协商分辨率：\(profile.width)×\(profile.height) @ \(config.targetFPS) FPS")
        }

        private func handleFramePull(_ payload: [UInt8], on client: ClientContext, now: TimeInterval) {
            guard let req = ZeehoPXCProtocol.decodeFramePullRequest(payload) else { return }
            if !demandActive {
                demandActive = true
                publishStats(status: "极核 PXC 正在按需推流", portConflict: false, force: true)
            }

            guard let frame = onPullFrame() else {
                return
            }

            let useJPEG = config.preferJPEG || req.preferJPEG
            let forceIDR = req.requestIDR || !sentFirstKeyframe
            let encodeStart = ProcessInfo.processInfo.systemUptime
            guard let encoded = videoEncoder.encode(
                frame: frame,
                targetWidth: activeScreenProfile.width,
                targetHeight: activeScreenProfile.height,
                fps: config.targetFPS,
                bitrateBps: config.preferredBitrateBps,
                preferJPEG: useJPEG,
                forceKeyframe: forceIDR,
                nowUptime: now
            ) else {
                return
            }

            let timestampMs = UInt32(truncatingIfNeeded: UInt64(max(0, now) * 1_000.0))
            let resp = ZeehoFramePullResponse(
                frameSeq: req.frameSeq,
                codec: encoded.codec,
                isKeyframe: encoded.isKeyframe,
                timestampMs: timestampMs,
                mediaBytes: [UInt8](encoded.data)
            )
            let packet = ZeehoPXCProtocol.encodeFramePullResponse(resp)
            do {
                try client.connection.sendAll(packet)
                if encoded.isKeyframe {
                    sentFirstKeyframe = true
                }
                let elapsedMs = (ProcessInfo.processInfo.systemUptime - encodeStart) * 1_000.0
                lastRTTMs = elapsedMs
                framesSent &+= 1
                recentSendTimes.append(now)
                recentSendTimes.removeAll { now - $0 > 2.0 }
                publishStats(status: "极核 PXC 正在按需推流", portConflict: false, force: false)
            } catch {
                client.connection.close()
            }
        }

        private func handleHeartbeat(_ payload: [UInt8], on client: ClientContext, now: TimeInterval) {
            guard let hb = ZeehoPXCProtocol.decodeHeartbeat(payload) else { return }
            let pong = ZeehoPXCProtocol.encodeHeartbeat(hb)
            try? client.connection.sendAll(pong)
            let nowMs = UInt32(truncatingIfNeeded: UInt64(max(0, now) * 1_000.0))
            if nowMs >= hb.timestampMs {
                let delta = Double(nowMs - hb.timestampMs)
                if delta <= 5_000.0 {
                    lastRTTMs = delta
                }
            }
        }

        private func publishStats(status: String, portConflict: Bool, force: Bool) {
            let now = ProcessInfo.processInfo.systemUptime
            guard force || status != lastStatusMessage || (now - lastStatsPublishUptime) >= 0.5 else {
                return
            }
            lastStatusMessage = status
            lastStatsPublishUptime = now
            recentSendTimes.removeAll { now - $0 > 2.0 }
            let isRunning = listenersLock.withLock { !closed && streamListener != nil }
            let connected = isRunning && !clients.isEmpty
            let stats = DisplayStats(
                isRunning: isRunning,
                dashboardConnected: connected,
                statusMessage: status,
                portConflictDetected: portConflict,
                rttMs: lastRTTMs,
                actualFPS: Double(recentSendTimes.count) / 2.0,
                framesSent: framesSent,
                skippedCongestionFrames: 0
            )
            onStats(stats, isRunning && demandActive)
        }

        func closeListenersImmediately() {
            let listeners: [ZeehoTCPListener] = listenersLock.withLock {
                closed = true
                let active = [streamListener, auxControlListener, auxStatusListener].compactMap { $0 }
                streamListener = nil
                auxControlListener = nil
                auxStatusListener = nil
                return active
            }
            for listener in listeners {
                listener.close()
            }
        }

        func close() {
            closeListenersImmediately()
            demandActive = false
            timer?.cancel()
            timer = nil
            for client in clients {
                client.connection.close()
            }
            clients.removeAll()
            videoEncoder.invalidate()
        }
    }
}
