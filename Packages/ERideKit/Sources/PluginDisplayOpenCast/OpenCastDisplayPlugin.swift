// SPDX-License-Identifier: GPL-3.0-or-later
// Clean-room OpenCast Slot 2 (`DisplayOutputPort`) push-driven RFC 6455 WebSocket + HTTP MJPEG streamer.

import ERideDomain
import Foundation

/// Slot 2 (`DisplayOutputPort`) push-driven local WebSocket + HTTP MJPEG display output plugin.
public final class OpenCastDisplayPlugin: DisplayOutputPort, @unchecked Sendable {
    public static let pluginID = "display.open_cast"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .displayOutput,
        displayName: "OpenCast 网页/WS 投屏",
        summary: "本地 RFC 6455 WebSocket (/ws) 与 HTTP MJPEG (/stream) 实时推流（默认端口 8848）",
        supportsBLEScanning: false,
        supportsDedicatedSettingsSheet: false
    )

    public let pluginID: String = OpenCastDisplayPlugin.pluginID
    public let displayName: String = "OpenCast 网页/WS 投屏"

    private let stateLock = NSLock()
    private let queue = DispatchQueue(label: "com.eridekit.display.open_cast", qos: .userInitiated)
    private var _config: OpenCastDisplayConfig
    private var _currentScreenProfile: DashScreenProfile
    private var _currentStats = DisplayStats()
    private var _acceptsVideoFrames = false
    private var _sessionEpoch: UInt64 = 0
    private var _listeningPort: UInt16?
    private var _pendingFrame: DisplayFrame?
    private var _frameDrainScheduled = false
    private var _onStatsChanged: (@Sendable (DisplayStats) -> Void)?
    private var _onScreenProfileChanged: (@Sendable (DashScreenProfile) -> Void)?
    private var _onDemandChanged: (@Sendable (Bool) -> Void)?
    private var _onPullFrameRequested: (@Sendable () -> DisplayFrame?)?
    private var _onLog: (@Sendable (String) -> Void)?
    private var session: StreamingSession?
    private var _activeSessionRef: StreamingSession?

    public var deliveryMode: DisplayDeliveryMode { .pushDriven(targetFps: stateLock.withLock { _config.targetFPS }) }
    public var currentScreenProfile: DashScreenProfile { stateLock.withLock { _currentScreenProfile } }
    public var acceptsVideoFrames: Bool { stateLock.withLock { _acceptsVideoFrames } }
    public var currentStats: DisplayStats { stateLock.withLock { _currentStats } }
    public var currentConfig: OpenCastDisplayConfig { stateLock.withLock { _config } }
    public var listeningPort: UInt16? { stateLock.withLock { _listeningPort } }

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

    public init(config: OpenCastDisplayConfig = OpenCastDisplayConfig()) {
        self._config = config
        self._currentScreenProfile = config.resolvedScreenProfile
    }

    deinit {
        let activeRef: StreamingSession? = stateLock.withLock {
            _sessionEpoch &+= 1; _acceptsVideoFrames = false; _listeningPort = nil
            _pendingFrame = nil; _frameDrainScheduled = false
            let ref = _activeSessionRef; _activeSessionRef = nil; return ref
        }
        activeRef?.closeListenersImmediately()
        let activeSession = session
        queue.async { activeSession?.close() }
    }

    public static func isAcceptableLANIPv4(_ ip: String) -> Bool {
        let t = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        guard LocalNetworkContext.isValidIPv4(t) else { return false }
        return t != "0.0.0.0" && !t.hasPrefix("127.") && !t.hasPrefix("169.254.") && !t.hasPrefix("192.168.169.") && !t.hasPrefix("192.168.49.")
    }

    public func matchesNetworkContext(_ ctx: LocalNetworkContext) -> Bool {
        (([ctx.preferredLocalIP].compactMap { $0 }) + ctx.allIPv4Addresses).contains { Self.isAcceptableLANIPv4($0) }
    }

    public func probeReachability(context: LocalNetworkContext, config: DisplayStartConfig?) async -> Bool {
        if currentStats.isRunning || matchesNetworkContext(context) { return true }
        if let explicit = config?.localIP, Self.isAcceptableLANIPv4(explicit) { return true }
        return false
    }

    public func start(config: DisplayStartConfig) {
        let effectiveFPS = max(1, min(60, config.targetFPS))
        let localIP = config.localIP.trimmingCharacters(in: .whitespacesAndNewlines)
        let decodedFromPluginData = config.pluginConfigData.flatMap { OpenCastDisplayConfig.decode(from: $0) }
        var resolvedConfig: OpenCastDisplayConfig
        if let decodedFromPluginData {
            resolvedConfig = decodedFromPluginData
        } else {
            resolvedConfig = stateLock.withLock { _config }
            if OpenCastScreenProfiles.preset(forID: config.screenProfile.id) != nil {
                resolvedConfig.screenProfileID = config.screenProfile.id
                resolvedConfig.customScreenProfile = nil; resolvedConfig.customWidth = nil; resolvedConfig.customHeight = nil
            } else if config.screenProfile.width >= OpenCastJPEGEncoder.minDimension, config.screenProfile.height >= OpenCastJPEGEncoder.minDimension {
                resolvedConfig.customScreenProfile = OpenCastScreenProfiles.sanitized(config.screenProfile)
            }
        }
        resolvedConfig.targetFPS = effectiveFPS
        resolvedConfig.idleFrameGateEnabled = config.idleFrameGateEnabled
        resolvedConfig.allowReusePort = config.allowReusePort
        if let sanitizedTarget = OpenCastDisplayConfig.sanitizeIP(config.targetIP), !(sanitizedTarget == localIP && localIP != "127.0.0.1") {
            resolvedConfig.targetIPOverride = sanitizedTarget
        }

        let initialProfile: DashScreenProfile
        if let decodedFromPluginData {
            initialProfile = decodedFromPluginData.resolvedScreenProfile
        } else if config.screenProfile.width >= OpenCastJPEGEncoder.minDimension, config.screenProfile.height >= OpenCastJPEGEncoder.minDimension {
            initialProfile = OpenCastScreenProfiles.sanitized(config.screenProfile)
        } else {
            initialProfile = resolvedConfig.resolvedScreenProfile
        }

        let initialStats = DisplayStats(isRunning: false, dashboardConnected: false, statusMessage: "正在启动 OpenCast 服务…", portConflictDetected: false)
        var profileChanged = false
        let (epoch, prevRef, shouldEmitDemandFalse, profileCB, demandCB, statsCB): (
            UInt64, StreamingSession?, Bool, (@Sendable (DashScreenProfile) -> Void)?, (@Sendable (Bool) -> Void)?, (@Sendable (DisplayStats) -> Void)?
        ) = stateLock.withLock {
            _sessionEpoch &+= 1
            let e = _sessionEpoch
            let prev = _activeSessionRef; _activeSessionRef = nil
            let emitFalse = _acceptsVideoFrames
            _config = resolvedConfig
            if _currentScreenProfile != initialProfile { _currentScreenProfile = initialProfile; profileChanged = true }
            _acceptsVideoFrames = false; _listeningPort = nil; _pendingFrame = nil; _frameDrainScheduled = false
            _currentStats = initialStats
            return (e, prev, emitFalse, profileChanged ? _onScreenProfileChanged : nil, emitFalse ? _onDemandChanged : nil, _onStatsChanged)
        }

        prevRef?.closeListenersImmediately()
        if isEpochCurrent(epoch) { profileCB?(initialProfile) }
        if shouldEmitDemandFalse && isEpochCurrent(epoch) { demandCB?(false) }
        if isEpochCurrent(epoch) { statsCB?(initialStats) }

        queue.async { [weak self] in
            guard let self, self.isEpochCurrent(epoch) else { return }
            self.session?.close(); self.session = nil
            let next = StreamingSession(
                queue: self.queue, config: resolvedConfig, localIP: localIP, screenProfile: initialProfile,
                onListeningPort: { [weak self] port in self?.setListeningPort(port, epoch: epoch) },
                onStats: { [weak self] stats, accepts in self?.publishStats(stats, acceptsFrames: accepts, forceDemandEmit: !stats.isRunning, epoch: epoch) },
                onLog: { [weak self] msg in guard let self, self.isEpochCurrent(epoch) else { return }; self.emitLog(msg) }
            )
            let registered = self.stateLock.withLock { () -> Bool in
                guard self._sessionEpoch == epoch else { return false }
                self._activeSessionRef = next; return true
            }
            guard registered else { next.close(); return }
            self.session = next
            next.start()
        }
    }

    public func stop() {
        let resetStats = DisplayStats()
        let (epoch, activeRef, demandCB, statsCB): (UInt64, StreamingSession?, (@Sendable (Bool) -> Void)?, (@Sendable (DisplayStats) -> Void)?) = stateLock.withLock {
            _sessionEpoch &+= 1
            let shouldEmit = _acceptsVideoFrames || _currentStats.isRunning
            _acceptsVideoFrames = false; _listeningPort = nil; _pendingFrame = nil; _frameDrainScheduled = false
            _currentStats = resetStats
            let ref = _activeSessionRef; _activeSessionRef = nil
            return (_sessionEpoch, ref, shouldEmit ? _onDemandChanged : nil, _onStatsChanged)
        }
        activeRef?.closeListenersImmediately()
        if isEpochCurrent(epoch) { demandCB?(false) }
        if isEpochCurrent(epoch) { statsCB?(resetStats) }
        queue.async { [weak self] in
            guard let self, self.isEpochCurrent(epoch) else { return }
            self.session?.close(); self.session = nil
        }
    }

    public func updateRuntime(targetFPS: Int, idleFrameGateEnabled: Bool) {
        let clampedFPS = max(1, min(60, targetFPS))
        let epoch = stateLock.withLock { () -> UInt64 in
            _config.targetFPS = clampedFPS; _config.idleFrameGateEnabled = idleFrameGateEnabled; return _sessionEpoch
        }
        queue.async { [weak self] in
            guard let self, self.isEpochCurrent(epoch) else { return }
            self.session?.updateRuntime(targetFPS: clampedFPS, idleFrameGateEnabled: idleFrameGateEnabled)
        }
    }

    public func submitFrame(_ frame: DisplayFrame) {
        let (shouldSchedule, epoch) = stateLock.withLock { () -> (Bool, UInt64) in
            guard _acceptsVideoFrames else { return (false, 0) }
            _pendingFrame = frame
            if _frameDrainScheduled { return (false, 0) }
            _frameDrainScheduled = true
            return (true, _sessionEpoch)
        }
        guard shouldSchedule else { return }
        queue.async { [weak self] in self?.drainLatestSubmittedFrame(epoch: epoch) }
    }

    private func drainLatestSubmittedFrame(epoch: UInt64) {
        let frame: DisplayFrame? = stateLock.withLock {
            guard _sessionEpoch == epoch else { return nil }
            _frameDrainScheduled = false
            let next = _pendingFrame; _pendingFrame = nil; return next
        }
        guard let frame, isEpochCurrent(epoch), let session else { return }
        session.broadcastFrame(frame)
    }

    private func isEpochCurrent(_ epoch: UInt64) -> Bool { stateLock.withLock { _sessionEpoch == epoch } }

    private func setListeningPort(_ port: UInt16?, epoch: UInt64) {
        stateLock.withLock { if _sessionEpoch == epoch { _listeningPort = port } }
    }

    private func publishStats(_ stats: DisplayStats, acceptsFrames: Bool, forceDemandEmit: Bool, epoch: UInt64) {
        let (ok, statsCB, demandCB): (Bool, (@Sendable (DisplayStats) -> Void)?, (@Sendable (Bool) -> Void)?) = stateLock.withLock {
            guard _sessionEpoch == epoch else { return (false, nil, nil) }
            let prev = _acceptsVideoFrames
            _acceptsVideoFrames = acceptsFrames
            _currentStats = stats
            let emitDemand = (prev != acceptsFrames) || (forceDemandEmit && !acceptsFrames)
            return (true, _onStatsChanged, emitDemand ? _onDemandChanged : nil)
        }
        guard ok else { return }
        if isEpochCurrent(epoch) { statsCB?(stats) }
        if isEpochCurrent(epoch) { demandCB?(acceptsFrames) }
    }

    private func emitLog(_ message: String) { stateLock.withLock { _onLog }?(message) }

    // MARK: - Internal Streaming Session

    private final class StreamingSession: @unchecked Sendable {
        private enum ClientMode {
            case httpRequest(buffer: [UInt8]), httpClosing, webSocket(decoder: OpenCastWebSocketStreamDecoder), mjpegStream
        }
        private final class ClientState {
            let connection: OpenCastTCPConnection
            var mode: ClientMode = .httpRequest(buffer: [])
            init(connection: OpenCastTCPConnection) { self.connection = connection }
            var isStreaming: Bool { if case .webSocket = mode { return true }; if case .mjpegStream = mode { return true }; return false }
        }

        private let queue: DispatchQueue
        private var config: OpenCastDisplayConfig
        private let localIP: String
        private let screenProfile: DashScreenProfile
        private let onListeningPort: @Sendable (UInt16?) -> Void
        private let onStats: @Sendable (DisplayStats, Bool) -> Void
        private let onLog: @Sendable (String) -> Void
        private let encoder = OpenCastJPEGEncoder()
        private let listenerLock = NSLock()
        private var listenerRef: OpenCastTCPListener?
        private var closed = false
        private var pollTimer: DispatchSourceTimer?
        private var clients: [ClientState] = []
        private var latestJPEGBytes: [UInt8] = []
        private var boundPort: UInt16 = 0
        private var isListening = false
        private var framesSent: UInt64 = 0
        private var skippedCongestionFrames: UInt64 = 0
        private var frameTimestamps: [TimeInterval] = []
        private var lastStatsPushUptime: TimeInterval = 0

        init(
            queue: DispatchQueue, config: OpenCastDisplayConfig, localIP: String, screenProfile: DashScreenProfile,
            onListeningPort: @escaping @Sendable (UInt16?) -> Void,
            onStats: @escaping @Sendable (DisplayStats, Bool) -> Void,
            onLog: @escaping @Sendable (String) -> Void
        ) {
            self.queue = queue; self.config = config; self.localIP = localIP; self.screenProfile = screenProfile
            self.onListeningPort = onListeningPort; self.onStats = onStats; self.onLog = onLog
        }

        func start() {
            guard !listenerLock.withLock({ closed }) else { return }
            let bindIP = localIP.isEmpty ? "0.0.0.0" : localIP
            do {
                let listener = try OpenCastTCPListener(localIP: bindIP, port: config.port, allowReusePort: config.allowReusePort)
                let keep = listenerLock.withLock { () -> Bool in if closed { return false }; listenerRef = listener; return true }
                guard keep else { listener.close(); return }
                boundPort = listener.actualPort; isListening = true
                onListeningPort(boundPort)
                guard !listenerLock.withLock({ closed }) else { return }
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + .milliseconds(5), repeating: .milliseconds(8))
                timer.setEventHandler { [weak self] in self?.pollIO() }
                timer.resume(); pollTimer = timer
                pushStats(force: true)
                onLog("OpenCast listening on \(bindIP):\(boundPort)")
            } catch {
                let conflict = (error as? OpenCastSocketError)?.isPortInUse ?? false
                let message = error.localizedDescription
                isListening = false; onListeningPort(nil)
                onStats(DisplayStats(isRunning: false, dashboardConnected: false, statusMessage: message, portConflictDetected: conflict), false)
                onLog("OpenCast start failed: \(message)")
            }
        }

        func closeListenersImmediately() {
            let listener = listenerLock.withLock { () -> OpenCastTCPListener? in closed = true; let l = listenerRef; listenerRef = nil; return l }
            listener?.close()
        }

        func close() {
            closeListenersImmediately()
            pollTimer?.cancel(); pollTimer = nil
            for client in clients { client.connection.close() }
            clients.removeAll(keepingCapacity: false)
            isListening = false; onListeningPort(nil)
        }

        func updateRuntime(targetFPS: Int, idleFrameGateEnabled: Bool) {
            config.targetFPS = targetFPS; config.idleFrameGateEnabled = idleFrameGateEnabled
        }

        func broadcastFrame(_ frame: DisplayFrame) {
            guard !listenerLock.withLock({ closed }), isListening,
                  let jpegData = encoder.encodeJPEG(frame: frame, targetWidth: screenProfile.width, targetHeight: screenProfile.height, quality: config.jpegQuality) else { return }
            let jpegBytes = [UInt8](jpegData)
            guard !jpegBytes.isEmpty else { return }
            latestJPEGBytes = jpegBytes
            let wsFrameBytes = OpenCastHTTPWebSocket.encodeServerFrame(opcode: .binary, payload: jpegBytes)
            let mjpegBytes = OpenCastHTTPWebSocket.mjpegFramePart(jpegBytes: jpegBytes)

            var delivered = 0, removed = false
            let skippedBefore = skippedCongestionFrames
            var dead: [Int] = []

            for (idx, client) in clients.enumerated() {
                let payload: [UInt8]
                switch client.mode {
                case .webSocket: payload = wsFrameBytes
                case .mjpegStream: payload = mjpegBytes
                case .httpRequest, .httpClosing: continue
                }
                if client.connection.hasPendingSend {
                    _ = try? client.connection.flushPending()
                    if client.connection.hasPendingSend { skippedCongestionFrames &+= 1; continue }
                }
                do {
                    _ = try client.connection.enqueueSend(payload); delivered += 1
                } catch {
                    client.connection.close(); dead.append(idx); removed = true
                }
            }
            for idx in dead.reversed() { clients.remove(at: idx) }
            if delivered > 0 {
                framesSent &+= 1
                let now = ProcessInfo.processInfo.systemUptime
                frameTimestamps.append(now)
                frameTimestamps.removeAll { now - $0 > 2.0 }
            }
            if delivered > 0 || removed || skippedCongestionFrames > skippedBefore {
                pushStats(force: removed || skippedCongestionFrames > skippedBefore)
            }
        }

        private func pollIO() {
            let (isClosed, listener) = listenerLock.withLock { (closed, listenerRef) }
            guard !isClosed else { return }
            if let listener {
                for _ in 0..<8 {
                    guard let conn = try? listener.accept() else { break }
                    clients.append(ClientState(connection: conn))
                }
            }
            var stateChanged = false
            var dead: [Int] = []
            for (idx, client) in clients.enumerated() {
                if listenerLock.withLock({ closed }) { break }
                if client.connection.hasPendingSend {
                    do {
                        if try client.connection.flushPending(), case .httpClosing = client.mode {
                            client.connection.close(); dead.append(idx); continue
                        }
                    } catch {
                        if client.isStreaming { stateChanged = true }
                        client.connection.close(); dead.append(idx); continue
                    }
                } else if case .httpClosing = client.mode {
                    client.connection.close(); dead.append(idx); continue
                }
                do {
                    guard let chunk = try client.connection.readAvailable() else { continue }
                    if handleIncomingData(chunk, for: client, stateChanged: &stateChanged) {
                        if client.isStreaming { stateChanged = true }
                        client.connection.close(); dead.append(idx)
                    }
                } catch {
                    if client.isStreaming { stateChanged = true }
                    client.connection.close(); dead.append(idx)
                }
            }
            for idx in dead.reversed() { clients.remove(at: idx) }
            if stateChanged { pushStats(force: true) }
        }

        private func handleIncomingData(_ chunk: Data, for client: ClientState, stateChanged: inout Bool) -> Bool {
            switch client.mode {
            case .httpClosing, .mjpegStream:
                return false
            case .httpRequest(var buffer):
                buffer.append(contentsOf: [UInt8](chunk))
                switch OpenCastHTTPParser.parse(bytes: buffer) {
                case .incomplete: client.mode = .httpRequest(buffer: buffer); return false
                case .error(let status, let reason): return sendHTTPError(client, status: status, reason: reason)
                case .parsed(let req, let rem): return handleHTTPRequest(req, remaining: rem, client: client, stateChanged: &stateChanged)
                }
            case .webSocket(let decoder):
                do {
                    for frame in try decoder.feed(chunk) {
                        switch frame.opcode {
                        case .ping:
                            _ = try? client.connection.enqueueSend(OpenCastHTTPWebSocket.encodeServerPongFrame(frame.payload))
                        case .close:
                            let code: UInt16 = frame.payload.count >= 2 ? (UInt16(frame.payload[0]) << 8) | UInt16(frame.payload[1]) : 1000
                            let drained = (try? client.connection.enqueueSend(OpenCastHTTPWebSocket.encodeServerCloseFrame(code: code))) ?? true
                            client.mode = .httpClosing; stateChanged = true; return drained
                        case .pong, .text, .binary, .continuation: break
                        }
                    }
                    return false
                } catch OpenCastWebSocketDecodeError.protocolError(let closeCode, _) {
                    let drained = (try? client.connection.enqueueSend(OpenCastHTTPWebSocket.encodeServerCloseFrame(code: closeCode))) ?? true
                    client.mode = .httpClosing; stateChanged = true; return drained
                } catch { return true }
            }
        }

        private func handleHTTPRequest(_ request: OpenCastHTTPRequest, remaining: [UInt8], client: ClientState, stateChanged: inout Bool) -> Bool {
            let hasUpgrade = (request.header(named: "upgrade") ?? "").lowercased().contains("websocket")
            if request.path == "/ws" || ((request.path == "/" || request.path == "/index.html") && hasUpgrade) {
                switch OpenCastHTTPWebSocket.validateWebSocketUpgrade(request) {
                case .rejected(let status, let reason, let extra):
                    return sendHTTPError(client, status: status, reason: reason, extraHeaders: extra)
                case .accepted(let acceptKey):
                    guard (try? client.connection.enqueueSend(OpenCastHTTPWebSocket.httpUpgradeResponse(acceptKey: acceptKey))) != nil else { return true }
                    client.mode = .webSocket(decoder: OpenCastWebSocketStreamDecoder()); stateChanged = true
                    if !latestJPEGBytes.isEmpty, (try? client.connection.enqueueSend(OpenCastHTTPWebSocket.encodeServerFrame(opcode: .binary, payload: latestJPEGBytes))) != nil {
                        framesSent &+= 1
                    }
                    return remaining.isEmpty ? false : handleIncomingData(Data(remaining), for: client, stateChanged: &stateChanged)
                }
            }

            let isHead = request.method == "HEAD"
            guard request.method == "GET" || isHead else {
                return sendHTTPError(client, status: 405, reason: "Method Not Allowed", extraHeaders: [("Allow", "GET, HEAD")])
            }
            switch request.path {
            case "/", "/index.html":
                return sendHTTP(client, status: 200, reason: "OK", contentType: "text/html; charset=utf-8",
                                body: OpenCastHTTPWebSocket.viewerHTMLBytes(width: screenProfile.width, height: screenProfile.height), headOnly: isHead)
            case "/stream":
                if isHead {
                    return sendHTTP(client, status: 200, reason: "OK", contentType: "multipart/x-mixed-replace; boundary=\(OpenCastHTTPWebSocket.mjpegBoundary)", body: [], headOnly: true)
                }
                guard (try? client.connection.enqueueSend(OpenCastHTTPWebSocket.mjpegStreamHeaders())) != nil else { return true }
                client.mode = .mjpegStream; stateChanged = true
                if !latestJPEGBytes.isEmpty, (try? client.connection.enqueueSend(OpenCastHTTPWebSocket.mjpegFramePart(jpegBytes: latestJPEGBytes))) != nil {
                    framesSent &+= 1
                }
                return false
            case "/frame.jpg":
                return latestJPEGBytes.isEmpty ? sendHTTPError(client, status: 503, reason: "Service Unavailable")
                    : sendHTTP(client, status: 200, reason: "OK", contentType: "image/jpeg", body: latestJPEGBytes, headOnly: isHead)
            case "/health", "/status":
                let json = "{\"pluginID\":\"\(OpenCastDisplayPlugin.pluginID)\",\"isRunning\":true,\"port\":\(boundPort),\"width\":\(screenProfile.width),\"height\":\(screenProfile.height),\"targetFPS\":\(config.targetFPS),\"dashboardConnected\":\(streamingClientCount > 0),\"framesSent\":\(framesSent),\"skippedCongestionFrames\":\(skippedCongestionFrames)}"
                return sendHTTP(client, status: 200, reason: "OK", contentType: "application/json; charset=utf-8", body: Array(json.utf8), headOnly: isHead)
            default:
                return sendHTTPError(client, status: 404, reason: "Not Found")
            }
        }

        private func sendHTTP(_ client: ClientState, status: Int, reason: String, contentType: String, body: [UInt8], extraHeaders: [(String, String)] = [], headOnly: Bool) -> Bool {
            let bytes = OpenCastHTTPWebSocket.httpResponse(status: status, reason: reason, contentType: contentType, body: body, extraHeaders: extraHeaders, headOnly: headOnly)
            guard let drained = try? client.connection.enqueueSend(bytes) else { return true }
            client.mode = .httpClosing; return drained
        }

        private func sendHTTPError(_ client: ClientState, status: Int, reason: String, extraHeaders: [(String, String)] = []) -> Bool {
            sendHTTP(client, status: status, reason: reason, contentType: "text/plain; charset=utf-8", body: Array("\(status) \(reason)\n".utf8), extraHeaders: extraHeaders, headOnly: false)
        }

        private var streamingClientCount: Int { clients.reduce(into: 0) { if $1.isStreaming { $0 += 1 } } }

        private func pushStats(force: Bool) {
            let now = ProcessInfo.processInfo.systemUptime
            if !force && (now - lastStatsPushUptime) < 0.25 { return }
            lastStatsPushUptime = now
            let active = streamingClientCount
            let host = localIP.isEmpty ? "127.0.0.1" : localIP
            let fps: Double = (frameTimestamps.count >= 2 && (frameTimestamps.last ?? 0) > (frameTimestamps.first ?? 0))
                ? Double(frameTimestamps.count - 1) / ((frameTimestamps.last ?? 0) - (frameTimestamps.first ?? 0)) : 0
            let running = isListening && !listenerLock.withLock { closed }
            let msg = active > 0 ? "推流中 http://\(host):\(boundPort)（\(active) 路已连接）" : "待命 http://\(host):\(boundPort)/ws 或 /stream"
            onStats(DisplayStats(isRunning: running, dashboardConnected: active > 0, statusMessage: msg, portConflictDetected: false, rttMs: nil, actualFPS: fps, framesSent: framesSent, skippedCongestionFrames: skippedCongestionFrames), running)
        }
    }
}
