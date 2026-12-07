import AVFoundation
import CoreImage
import ERideDomain
import Foundation
import ImageIO
import VideoToolbox

/// Supported Ninebot external dashboard models and transport specifications.
public enum NinebotDashboardModel: String, CaseIterable, Identifiable, Codable, Sendable {
    case fiveInch = "5inch"
    case fourThreeInch = "4.3inch"
    case sevenInch = "7inch"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .fiveInch: return "九号 5 寸全彩屏"
        case .fourThreeInch: return "九号 4.3 寸屏 (实验)"
        case .sevenInch: return "九号 7 寸宽屏 (实验)"
        }
    }

    public var resolution: (width: Int, height: Int) {
        switch self {
        case .fiveInch: return (848, 480)
        case .fourThreeInch: return (480, 272)
        case .sevenInch: return (1024, 600)
        }
    }

    public var defaultIP: String {
        switch self {
        case .fourThreeInch: return "192.168.169.1"
        case .fiveInch, .sevenInch: return "192.168.1.1"
        }
    }

    public var defaultFPS: Int {
        switch self {
        case .fiveInch: return 15
        case .fourThreeInch: return 10
        case .sevenInch: return 25
        }
    }

    public var protocolSummary: String {
        switch self {
        case .fiveInch: return "848×480 · H.264/UDP 5012/5013"
        case .fourThreeInch: return "480×272 · JPEG/RTP UDP 5012/5013"
        case .sevenInch: return "1024×600 · H.264/KCP 5012/5013"
        }
    }

    public var screenProfile: DashScreenProfile {
        switch self {
        case .fiveInch:
            return DashScreenProfile(
                id: "display.ninebot.5inch",
                displayName: displayName,
                width: 848,
                height: 480,
                insets: DashInsets(top: 46, left: 0, bottom: 0, right: 0),
                floatingKeepout: KeepoutZone(
                    id: "top_right_overlay",
                    anchor: .topRight,
                    x: 616,
                    y: 46,
                    width: 232,
                    height: 214,
                    label: "原生浮层"
                ),
                extraKeepouts: [
                    KeepoutZone(
                        id: "top_status_bar",
                        anchor: .topBar,
                        x: 0,
                        y: 0,
                        width: 848,
                        height: 46,
                        label: "顶部状态栏"
                    )
                ],
                maxFps: 30,
                preferredBitrateBps: 1_450_000
            )
        case .fourThreeInch:
            return DashScreenProfile(
                id: "display.ninebot.4_3inch",
                displayName: displayName,
                width: 480,
                height: 272,
                insets: DashInsets(),
                floatingKeepout: nil,
                extraKeepouts: [],
                maxFps: 15,
                preferredBitrateBps: 800_000
            )
        case .sevenInch:
            return DashScreenProfile(
                id: "display.ninebot.7inch",
                displayName: displayName,
                width: 1024,
                height: 600,
                insets: DashInsets(top: 46, left: 0, bottom: 0, right: 0),
                floatingKeepout: KeepoutZone(
                    id: "top_right_overlay_7in",
                    anchor: .topRight,
                    x: 760,
                    y: 46,
                    width: 264,
                    height: 240,
                    label: "原生浮层"
                ),
                extraKeepouts: [
                    KeepoutZone(
                        id: "top_status_bar_7in",
                        anchor: .topBar,
                        x: 0,
                        y: 0,
                        width: 1024,
                        height: 46,
                        label: "顶部状态栏"
                    )
                ],
                maxFps: 30,
                preferredBitrateBps: 2_000_000
            )
        }
    }

    public static func matching(screenProfile: DashScreenProfile) -> NinebotDashboardModel {
        if screenProfile.id.contains("4_3inch") || (screenProfile.width == 480 && screenProfile.height == 272) {
            return .fourThreeInch
        }
        if screenProfile.id.contains("7inch") || (screenProfile.width == 1024 && screenProfile.height == 600) {
            return .sevenInch
        }
        return .fiveInch
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = (try? container.decode(String.self)) ?? ""
        self = NinebotDashboardModel(rawValue: raw) ?? .fiveInch
    }
}

/// Per-vehicle display output configuration persisted under `VehicleProfile.pluginConfigs["display.ninebot"]`.
public struct NinebotDisplayConfig: Codable, Equatable, Sendable {
    public var model: NinebotDashboardModel
    public var targetIPOverride: String?
    public var targetFPS: Int
    public var idleFrameGateEnabled: Bool
    public var allowReusePort: Bool

    public init(
        model: NinebotDashboardModel = .fiveInch,
        targetIPOverride: String? = nil,
        targetFPS: Int? = nil,
        idleFrameGateEnabled: Bool = true,
        allowReusePort: Bool = false
    ) {
        self.model = model
        self.targetIPOverride = Self.sanitizeIP(targetIPOverride)
        self.targetFPS = max(1, min(30, targetFPS ?? model.defaultFPS))
        self.idleFrameGateEnabled = idleFrameGateEnabled
        self.allowReusePort = allowReusePort
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedModel = (try? container.decodeIfPresent(NinebotDashboardModel.self, forKey: .model)) ?? .fiveInch
        self.model = decodedModel
        self.targetIPOverride = Self.sanitizeIP(try? container.decodeIfPresent(String.self, forKey: .targetIPOverride))
        let fps = (try? container.decodeIfPresent(Int.self, forKey: .targetFPS)) ?? decodedModel.defaultFPS
        self.targetFPS = max(1, min(30, fps))
        self.idleFrameGateEnabled = (try? container.decodeIfPresent(Bool.self, forKey: .idleFrameGateEnabled)) ?? true
        self.allowReusePort = (try? container.decodeIfPresent(Bool.self, forKey: .allowReusePort)) ?? false
    }

    public static func decode(from profile: VehicleProfile, pluginID: String = NinebotDisplayPlugin.pluginID) -> NinebotDisplayConfig {
        guard let data = profile.pluginConfigs[pluginID],
              let decoded = try? JSONDecoder().decode(NinebotDisplayConfig.self, from: data) else {
            return NinebotDisplayConfig()
        }
        return decoded
    }

    public func encodedData() -> Data? {
        try? JSONEncoder().encode(self)
    }

    public func effectiveTargetIP(for context: LocalNetworkContext) -> String {
        if let override = targetIPOverride, LocalNetworkContext.isValidIPv4(override) {
            return override
        }
        return NinebotDisplayPlugin.suggestedTargetIP(for: context) ?? model.defaultIP
    }

    private static func sanitizeIP(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              LocalNetworkContext.isValidIPv4(trimmed) else {
            return nil
        }
        return trimmed
    }
}

/// Slot 2 (`DisplayOutputPort`) push-driven display streaming plugin for Ninebot 5" / 4.3" / 7" dashboards.
public final class NinebotDisplayPlugin: DisplayOutputPort, @unchecked Sendable {
    public static let pluginID = "display.ninebot"

    public static let settingsDescriptor = PluginSettingsDescriptor(
        pluginID: pluginID,
        slotKind: .displayOutput,
        displayName: "九号仪表投屏",
        summary: "支持 5 寸 H.264/UDP、4.3 寸 JPEG/RTP 与 7 寸 KCP 协议",
        supportsBLEScanning: false,
        supportsDedicatedSettingsSheet: true
    )

    public let pluginID: String = NinebotDisplayPlugin.pluginID
    public let displayName: String = "九号仪表投屏"

    private let stateLock = NSLock()
    private let queue = DispatchQueue(label: "com.eridekit.display.ninebot", qos: .userInitiated)

    private var _config: NinebotDisplayConfig
    private var _currentScreenProfile: DashScreenProfile
    private var _currentStats = DisplayStats()
    private var _acceptsVideoFrames: Bool = false
    private var _pendingFrame: DisplayFrame?
    private var _frameDrainScheduled: Bool = false
    private var _sessionEpoch: UInt64 = 0

    private var _onStatsChanged: (@Sendable (DisplayStats) -> Void)?
    private var _onScreenProfileChanged: (@Sendable (DashScreenProfile) -> Void)?
    private var _onDemandChanged: (@Sendable (Bool) -> Void)?
    private var _onPullFrameRequested: (@Sendable () -> DisplayFrame?)?
    private var _onLog: (@Sendable (String) -> Void)?

    public var deliveryMode: DisplayDeliveryMode {
        let cfg = stateLock.withLock { _config }
        return .pushDriven(targetFps: cfg.targetFPS)
    }

    public var currentScreenProfile: DashScreenProfile {
        stateLock.withLock { _currentScreenProfile }
    }

    public var acceptsVideoFrames: Bool {
        stateLock.withLock { _acceptsVideoFrames }
    }

    public var currentStats: DisplayStats {
        stateLock.withLock { _currentStats }
    }

    public var currentConfig: NinebotDisplayConfig {
        stateLock.withLock { _config }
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

    // Serial streaming session state (accessed ONLY on `queue`, closed in `deinit`)
    private var session: StreamingSession?

    public init(config: NinebotDisplayConfig = NinebotDisplayConfig()) {
        self._config = config
        self._currentScreenProfile = config.model.screenProfile
    }

    deinit {
        stateLock.withLock {
            _sessionEpoch &+= 1
            _acceptsVideoFrames = false
            _pendingFrame = nil
            _frameDrainScheduled = false
        }
        let activeSession = session
        queue.async {
            activeSession?.close()
        }
    }

    // MARK: - Network Matching & Reachability Probe

    public static func suggestedTargetIP(for ctx: LocalNetworkContext) -> String? {
        let candidates = ([ctx.preferredLocalIP].compactMap { $0 }) + ctx.allIPv4Addresses
        for ip in candidates {
            if ip.hasPrefix("192.168.169.") { return "192.168.169.1" }
            if ip.hasPrefix("192.168.49.") { return "192.168.49.1" }
            if ip.hasPrefix("192.168.1.") { return "192.168.1.1" }
        }
        return nil
    }

    public func matchesNetworkContext(_ ctx: LocalNetworkContext) -> Bool {
        Self.suggestedTargetIP(for: ctx) != nil
    }

    public func probeReachability(context: LocalNetworkContext, config: DisplayStartConfig?) async -> Bool {
        let localIP = config?.localIP ?? context.preferredLocalIP ?? ""
        let model = currentConfig.model
        let targetIP = config?.targetIP ?? Self.suggestedTargetIP(for: context) ?? model.defaultIP
        guard LocalNetworkContext.isValidIPv4(localIP), LocalNetworkContext.isValidIPv4(targetIP) else {
            return false
        }

        let socket: NinebotUDPSocket
        do {
            socket = try NinebotUDPSocket(
                localIP: localIP,
                localPort: 0,
                remoteIP: targetIP,
                remotePort: NinebotH264Packetizer.controlPort,
                allowReusePort: config?.allowReusePort ?? false
            )
        } catch {
            return false
        }
        defer { socket.close() }

        let hb = model == .fourThreeInch
            ? NinebotJPEGPacketizer.heartbeat(counter: 1)
            : NinebotH264Packetizer.heartbeat(counter: 1)
        do {
            try socket.send(hb, retryOnBackpressure: false)
        } catch {
            return false
        }

        let deadline = ProcessInfo.processInfo.systemUptime + 0.35
        while ProcessInfo.processInfo.systemUptime < deadline {
            if let reply = try? socket.receive(), !reply.isEmpty {
                return true
            }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        return false
    }

    // MARK: - DisplayOutputPort Lifecycle

    public func start(config: DisplayStartConfig) {
        let effectiveTargetFPS = max(1, min(30, config.targetFPS))
        let resolvedPluginConfig: NinebotDisplayConfig
        if let data = config.pluginConfigData,
           let decoded = try? JSONDecoder().decode(NinebotDisplayConfig.self, from: data) {
            var synced = decoded
            synced.targetFPS = effectiveTargetFPS
            synced.idleFrameGateEnabled = config.idleFrameGateEnabled
            synced.allowReusePort = config.allowReusePort
            resolvedPluginConfig = synced
        } else {
            let inferredModel = NinebotDashboardModel.matching(screenProfile: config.screenProfile)
            resolvedPluginConfig = NinebotDisplayConfig(
                model: inferredModel,
                targetIPOverride: config.targetIP,
                targetFPS: effectiveTargetFPS,
                idleFrameGateEnabled: config.idleFrameGateEnabled,
                allowReusePort: config.allowReusePort
            )
        }

        let targetProfile = resolvedPluginConfig.model.screenProfile
        var profileChanged = false
        let profileCB: (@Sendable (DashScreenProfile) -> Void)?
        let demandCB: (@Sendable (Bool) -> Void)?
        let epoch: UInt64

        stateLock.lock()
        _sessionEpoch &+= 1
        epoch = _sessionEpoch
        _config = resolvedPluginConfig
        if _currentScreenProfile != targetProfile {
            _currentScreenProfile = targetProfile
            profileChanged = true
        }
        _acceptsVideoFrames = true
        _pendingFrame = nil
        _frameDrainScheduled = false
        _currentStats = DisplayStats()
        profileCB = profileChanged ? _onScreenProfileChanged : nil
        demandCB = _onDemandChanged
        stateLock.unlock()

        if isEpochCurrent(epoch) {
            profileCB?(targetProfile)
        }
        if isEpochCurrent(epoch) {
            demandCB?(true)
        }

        queue.async { [weak self] in
            guard let self, self.isEpochCurrent(epoch) else { return }
            self.session?.close()
            self.session = nil
            let next = StreamingSession(
                queue: self.queue,
                model: resolvedPluginConfig.model,
                localIP: config.localIP,
                targetIP: config.targetIP,
                targetFPS: effectiveTargetFPS,
                allowReusePort: config.allowReusePort,
                onStats: { [weak self] stats, accepts in
                    self?.publishStats(stats, acceptsFrames: accepts, epoch: epoch)
                },
                onLog: { [weak self] msg in
                    guard let self, self.isEpochCurrent(epoch) else { return }
                    self.emitLog(msg)
                }
            )
            self.session = next
            next.start()
        }
    }

    public func stop() {
        let demandCB: (@Sendable (Bool) -> Void)?
        let statsCB: (@Sendable (DisplayStats) -> Void)?
        let resetStats = DisplayStats()
        let epoch: UInt64

        stateLock.lock()
        _sessionEpoch &+= 1
        epoch = _sessionEpoch
        let wasAccepting = _acceptsVideoFrames
        _acceptsVideoFrames = false
        _pendingFrame = nil
        _frameDrainScheduled = false
        _currentStats = resetStats
        demandCB = wasAccepting ? _onDemandChanged : nil
        statsCB = _onStatsChanged
        stateLock.unlock()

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
        let clampedFPS = max(1, min(30, targetFPS))
        let epoch: UInt64 = stateLock.withLock {
            _config.targetFPS = clampedFPS
            _config.idleFrameGateEnabled = idleFrameGateEnabled
            return _sessionEpoch
        }
        queue.async { [weak self] in
            guard let self, self.isEpochCurrent(epoch) else { return }
            self.session?.updateTargetFPS(clampedFPS)
        }
    }

    public func submitFrame(_ frame: DisplayFrame) {
        let (shouldSchedule, epoch): (Bool, UInt64) = stateLock.withLock {
            guard _acceptsVideoFrames else { return (false, 0) }
            _pendingFrame = frame
            if _frameDrainScheduled {
                return (false, 0)
            }
            _frameDrainScheduled = true
            return (true, _sessionEpoch)
        }
        guard shouldSchedule else { return }

        queue.async { [weak self] in
            self?.drainLatestSubmittedFrame(epoch: epoch)
        }
    }

    private func drainLatestSubmittedFrame(epoch: UInt64) {
        let frame: DisplayFrame? = stateLock.withLock {
            guard _sessionEpoch == epoch else { return nil }
            _frameDrainScheduled = false
            let next = _pendingFrame
            _pendingFrame = nil
            return next
        }
        guard let frame, isEpochCurrent(epoch), let session else { return }
        session.encodeAndSendFrame(frame)
    }

    private func publishStats(_ stats: DisplayStats, acceptsFrames: Bool, epoch: UInt64) {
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
        demandCB = (prevAccepts != acceptsFrames) ? _onDemandChanged : nil
        stateLock.unlock()

        if isEpochCurrent(epoch) {
            statsCB?(stats)
        }
        if isEpochCurrent(epoch) {
            demandCB?(acceptsFrames)
        }
    }

    private func isEpochCurrent(_ epoch: UInt64) -> Bool {
        stateLock.withLock { _sessionEpoch == epoch }
    }

    private func emitLog(_ message: String) {
        let cb = stateLock.withLock { _onLog }
        cb?(message)
    }

    // MARK: - Zero-Copy CVPixelBuffer Unwrap & Raw Pixel Fallback

    /// Extracts a `CVPixelBuffer` from `DisplayFrame.nativeBuffer` via `CFGetTypeID` + `unsafeBitCast`,
    /// falling back to `frame.pixelData` (`bgra32` / `rgba32`) if `nativeBuffer` is absent or incompatible.
    public static func extractPixelBuffer(from frame: DisplayFrame) -> CVPixelBuffer? {
        if let native = frame.nativeBuffer {
            let cfObject = native as CFTypeRef
            if CFGetTypeID(cfObject) == CVPixelBufferGetTypeID() {
                return unsafeBitCast(cfObject, to: CVPixelBuffer.self)
            }
        }

        guard let pixelData = frame.pixelData,
              frame.width > 0,
              frame.height > 0 else {
            return nil
        }
        let (rowByteCount, rowOverflow) = frame.width.multipliedReportingOverflow(by: 4)
        guard !rowOverflow, frame.bytesPerRow >= rowByteCount else {
            return nil
        }
        let (requiredBytes, totalOverflow) = frame.bytesPerRow.multipliedReportingOverflow(by: frame.height)
        guard !totalOverflow, pixelData.count >= requiredBytes else {
            return nil
        }

        let sourceBytes = Array(pixelData)
        guard sourceBytes.count >= requiredBytes else { return nil }

        var pixelBuffer: CVPixelBuffer?
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            frame.width,
            frame.height,
            kCVPixelFormatType_32BGRA,
            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let pixelBuffer else { return nil }

        CVPixelBufferLockBaseAddress(pixelBuffer, [])
        defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

        guard let baseAddress = CVPixelBufferGetBaseAddress(pixelBuffer) else {
            return nil
        }

        let destBytesPerRow = CVPixelBufferGetBytesPerRow(pixelBuffer)
        let destPtr = baseAddress.assumingMemoryBound(to: UInt8.self)

        for row in 0..<frame.height {
            let srcRowStart = row * frame.bytesPerRow
            let dstRowPtr = destPtr.advanced(by: row * destBytesPerRow)
            switch frame.pixelFormat {
            case .bgra32:
                sourceBytes.withUnsafeBufferPointer { buf in
                    guard let srcBase = buf.baseAddress else { return }
                    dstRowPtr.update(from: srcBase.advanced(by: srcRowStart), count: min(rowByteCount, destBytesPerRow))
                }
            case .rgba32:
                for col in 0..<frame.width {
                    let s = srcRowStart + col * 4
                    let d = col * 4
                    dstRowPtr[d + 0] = sourceBytes[s + 2] // B
                    dstRowPtr[d + 1] = sourceBytes[s + 1] // G
                    dstRowPtr[d + 2] = sourceBytes[s + 0] // R
                    dstRowPtr[d + 3] = sourceBytes[s + 3] // A
                }
            }
        }
        return pixelBuffer
    }

    // MARK: - Internal Streaming Session

    private final class StreamingSession: @unchecked Sendable {
        private let queue: DispatchQueue
        private let model: NinebotDashboardModel
        private let localIP: String
        private let targetIP: String
        private var targetFPS: Int
        private let allowReusePort: Bool
        private let onStats: @Sendable (DisplayStats, Bool) -> Void
        private let onLog: @Sendable (String) -> Void

        private let encoderLock = NSLock()
        private var closed = false
        private var timer: DispatchSourceTimer?
        private var videoSocket: NinebotUDPSocket?
        private var controlSocket: NinebotUDPSocket?
        private var kcp: NinebotKCPVideo?
        private var encoder: NinebotH264Encoder?
        private var encodedResult: Result<H264EncodedFrame, Error>?

        private let h264Packetizer = NinebotH264Packetizer()
        private lazy var jpegPacketizer = NinebotJPEGPacketizer()
        private lazy var ciContext = CIContext(options: [.useSoftwareRenderer: false, .cacheIntermediates: false])

        private var pacer = NinebotHeartbeatPacer()
        private var governor = NinebotCongestionGovernor()

        private let originUptime = ProcessInfo.processInfo.systemUptime
        private var lastKeyframe = -Double.infinity
        private var lastCodecFailure = -Double.infinity
        private var sentPicture = false
        private var acknowledgedVideo = false
        private var jpegTimestamp: UInt32 = 0
        private var framesSent: UInt64 = 0
        private var recentSendTimes: [TimeInterval] = []
        private var lastStatsPublish = 0.0
        private var lastReportedStatus = ""

        private var isSevenInch: Bool { model == .sevenInch }
        private var isJPEG: Bool { model == .fourThreeInch }

        init(
            queue: DispatchQueue,
            model: NinebotDashboardModel,
            localIP: String,
            targetIP: String,
            targetFPS: Int,
            allowReusePort: Bool,
            onStats: @escaping @Sendable (DisplayStats, Bool) -> Void,
            onLog: @escaping @Sendable (String) -> Void
        ) {
            self.queue = queue
            self.model = model
            self.localIP = localIP
            self.targetIP = targetIP
            self.targetFPS = targetFPS
            self.allowReusePort = allowReusePort
            self.onStats = onStats
            self.onLog = onLog
            if model == .fourThreeInch {
                pacer.reset(initialCounter: .max)
            }
        }

        func updateTargetFPS(_ fps: Int) {
            targetFPS = max(1, min(30, fps))
        }

        func start() {
            guard !closed else { return }
            do {
                let videoPort = NinebotH264Packetizer.videoPort
                let controlPort = NinebotH264Packetizer.controlPort
                videoSocket = try NinebotUDPSocket(
                    localIP: localIP,
                    localPort: videoPort,
                    remoteIP: targetIP,
                    remotePort: videoPort,
                    allowReusePort: allowReusePort
                )
                controlSocket = try NinebotUDPSocket(
                    localIP: localIP,
                    localPort: controlPort,
                    remoteIP: targetIP,
                    remotePort: controlPort,
                    allowReusePort: allowReusePort
                )
                onLog("开始推流 \(model.displayName)（\(model.protocolSummary) · \(localIP) → \(targetIP) · \(targetFPS) FPS）")
                publishStats(status: "等待九号仪表回应…", portConflict: false, force: true)

                let tickMs = isSevenInch ? 10 : 16
                let source = DispatchSource.makeTimerSource(queue: queue)
                source.schedule(deadline: .now(), repeating: .milliseconds(tickMs), leeway: .milliseconds(2))
                source.setEventHandler { [weak self] in
                    self?.controlTick()
                }
                timer = source
                source.resume()
            } catch {
                let conflict = (error as? NinebotSocketError)?.isPortInUse ?? false
                let msg = error.localizedDescription
                onLog("投屏启动失败：\(msg)")
                close()
                publishStats(status: msg, portConflict: conflict, force: true)
            }
        }

        private func controlTick() {
            guard !closed, let videoSocket, let controlSocket else { return }
            let now = ProcessInfo.processInfo.systemUptime

            do {
                if let nextCounter = pacer.pollCounterToSend(at: now, interval: 1.0) {
                    let hb = isJPEG ? NinebotJPEGPacketizer.heartbeat(counter: nextCounter)
                                    : NinebotH264Packetizer.heartbeat(counter: nextCounter)
                    do {
                        try controlSocket.send(hb)
                    } catch let err as NinebotSocketError where err.isTransient {}
                }

                for _ in 0..<8 {
                    guard let response = try controlSocket.receive() else { break }
                    if isSevenInch, let reply = NinebotH264Packetizer.sevenInchHeartbeatReply(response) {
                        if pacer.recordReply(replyCounter: reply.counter, at: now) {
                            if let rtt = pacer.lastRTTMs { governor.observeRTT(rtt, at: now) }
                            if kcp == nil {
                                kcp = try NinebotKCPVideo(socket: videoSocket, conversation: reply.conversation)
                                onLog("九号 7 寸协商 KCP 会话号：\(reply.conversation)")
                            }
                        }
                    } else if !isSevenInch, let replyCounter = NinebotH264Packetizer.heartbeatReplyCounter(response) {
                        if pacer.recordReply(replyCounter: replyCounter, at: now), let rtt = pacer.lastRTTMs {
                            governor.observeRTT(rtt, at: now)
                        }
                    }
                }

                if isSevenInch, let kcp {
                    if try kcp.poll(at: now), !acknowledgedVideo {
                        acknowledgedVideo = true
                        onLog("九号 7 寸已确认 KCP 视频流")
                    }
                }

                let alive = pacer.isDashboardAlive(at: now, timeout: 4.0)
                let statusText: String
                if alive {
                    if isSevenInch && !acknowledgedVideo {
                        statusText = sentPicture ? "等待 7 寸仪表确认数据…" : "仪表已回应，准备推流…"
                    } else {
                        statusText = sentPicture ? "仪表已回应 · 正在推流" : "仪表已回应，准备推流…"
                    }
                } else if now - originUptime > 4.0 {
                    statusText = "未收到仪表回应，请检查仪表热点与投屏页"
                } else {
                    statusText = "等待九号仪表回应…"
                }
                publishStats(status: statusText, portConflict: false, force: false)
            } catch {
                let conflict = (error as? NinebotSocketError)?.isPortInUse ?? false
                onLog("推流异常终止：\(error.localizedDescription)")
                close()
                publishStats(status: "推流异常：\(error.localizedDescription)", portConflict: conflict, force: true)
            }
        }

        func encodeAndSendFrame(_ frame: DisplayFrame) {
            guard !closed, let videoSocket else { return }
            let now = (frame.timestampUptime.isFinite && frame.timestampUptime > 0)
                ? frame.timestampUptime
                : ProcessInfo.processInfo.systemUptime

            if isSevenInch {
                guard let kcp, kcp.canAcceptFrame else { return }
            }
            guard governor.shouldSendFrame(at: now) else {
                publishStats(status: lastReportedStatus, portConflict: false, force: false)
                return
            }
            guard let pixelBuffer = NinebotDisplayPlugin.extractPixelBuffer(from: frame) else {
                return
            }

            do {
                if isJPEG {
                    try sendJPEG(pixelBuffer, to: videoSocket, at: now)
                } else {
                    try sendH264(pixelBuffer, to: videoSocket, at: now)
                }
            } catch {
                let conflict = (error as? NinebotSocketError)?.isPortInUse ?? false
                onLog("帧发送异常：\(error.localizedDescription)")
                close()
                publishStats(status: "推流异常：\(error.localizedDescription)", portConflict: conflict, force: true)
            }
        }

        private func sendJPEG(_ pixelBuffer: CVPixelBuffer, to videoSocket: NinebotUDPSocket, at now: TimeInterval) throws {
            let res = model.resolution
            let bounds = CGRect(x: 0, y: 0, width: res.width, height: res.height)
            let scaled = fittedCanvas(pixelBuffer, in: bounds)
            guard let jpeg = ciContext.jpegRepresentation(
                of: scaled,
                colorSpace: CGColorSpaceCreateDeviceRGB(),
                options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.78]
            ) else { return }

            jpegTimestamp = Self.millisecondsUInt32(from: Date().timeIntervalSince1970)
            let packets = try jpegPacketizer.packets(for: jpeg, timestamp: jpegTimestamp)
            do {
                for packet in packets {
                    guard !closed else { return }
                    try videoSocket.send(packet)
                }
                sentPicture = true
                recordFrameSent(at: now)
            } catch let err as NinebotSocketError where err.isTransient {
                governor.recordTransientSendDrop(at: now)
            }
        }

        private func sendH264(_ pixelBuffer: CVPixelBuffer, to videoSocket: NinebotUDPSocket, at now: TimeInterval) throws {
            guard let encoded = encodeH264(pixelBuffer, at: now) else { return }
            let timestamp = Self.millisecondsUInt32(from: now)
            let packets = h264Packetizer.packets(
                for: encoded.data,
                timestampMilliseconds: timestamp,
                isKeyframe: encoded.isKeyframe,
                repeatKeyframe: false
            )
            do {
                if isSevenInch {
                    guard let kcp, try kcp.enqueueFrame(packets) else {
                        lastKeyframe = -.infinity
                        return
                    }
                } else {
                    for (idx, packet) in packets.enumerated() {
                        guard !closed else { return }
                        try videoSocket.send(packet)
                        if packets.count > 12, idx + 1 < packets.count, (idx + 1).isMultiple(of: 8) {
                            usleep(650)
                        }
                    }
                }
                sentPicture = true
                if encoded.isKeyframe { lastKeyframe = now }
                recordFrameSent(at: now)
            } catch let err as NinebotSocketError where err.isTransient {
                lastKeyframe = -.infinity
                governor.recordTransientSendDrop(at: now)
            }
        }

        private func encodeH264(_ pixelBuffer: CVPixelBuffer, at now: TimeInterval) -> H264EncodedFrame? {
            do {
                let res = model.resolution
                if encoder == nil {
                    guard now - lastCodecFailure >= 0.5 else { return nil }
                    let bitrate = isSevenInch ? 2_000_000 : 1_450_000
                    let profile = isSevenInch ? kVTProfileLevel_H264_Baseline_3_1 : kVTProfileLevel_H264_Baseline_AutoLevel
                    encoder = try NinebotH264Encoder(
                        width: res.width,
                        height: res.height,
                        fps: targetFPS,
                        bitrate: bitrate,
                        profileLevel: profile
                    ) { [weak self] result in
                        guard let self else { return }
                        self.encoderLock.withLock { self.encodedResult = result }
                    }
                    lastKeyframe = -.infinity
                }
                guard let encoder else { return nil }
                let prepared = try scaleIfNeeded(pixelBuffer, width: res.width, height: res.height)
                try encoder.encode(
                    prepared,
                    presentationTime: CMTime(seconds: now, preferredTimescale: 1_000_000),
                    forceKeyframe: now - lastKeyframe >= 0.75
                )
                encoder.complete()
                let result = encoderLock.withLock { () -> Result<H264EncodedFrame, Error>? in
                    defer { encodedResult = nil }
                    return encodedResult
                }
                return try result?.get()
            } catch H264EncoderError.frameDropped {
                return nil
            } catch {
                encoder?.invalidate()
                encoder = nil
                encoderLock.withLock { encodedResult = nil }
                if now - lastCodecFailure > 4.0 {
                    onLog("H.264 编码器自动重建：\(error.localizedDescription)")
                }
                lastCodecFailure = now
                return nil
            }
        }

        private func scaleIfNeeded(_ image: CVPixelBuffer, width: Int, height: Int) throws -> CVPixelBuffer {
            if CVPixelBufferGetWidth(image) == width && CVPixelBufferGetHeight(image) == height {
                return image
            }
            var buffer: CVPixelBuffer?
            let status = CVPixelBufferCreate(
                kCFAllocatorDefault,
                width,
                height,
                kCVPixelFormatType_32BGRA,
                [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary,
                &buffer
            )
            guard status == kCVReturnSuccess, let buffer else {
                throw H264EncoderError.missingBlockBuffer
            }
            let bounds = CGRect(x: 0, y: 0, width: width, height: height)
            ciContext.render(fittedCanvas(image, in: bounds), to: buffer, bounds: bounds, colorSpace: CGColorSpaceCreateDeviceRGB())
            return buffer
        }

        private func fittedCanvas(_ image: CVPixelBuffer, in bounds: CGRect) -> CIImage {
            let source = CIImage(cvPixelBuffer: image)
            let scale = min(bounds.width / source.extent.width, bounds.height / source.extent.height)
            let scaled = source.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            let dx = (bounds.width - scaled.extent.width) / 2
            let dy = (bounds.height - scaled.extent.height) / 2
            return scaled
                .transformed(by: CGAffineTransform(translationX: dx, y: dy))
                .composited(over: CIImage(color: .black))
                .cropped(to: bounds)
        }

        private func recordFrameSent(at now: TimeInterval) {
            framesSent &+= 1
            governor.recordFrameSent()
            recentSendTimes.append(now)
            recentSendTimes.removeAll { now - $0 > 2.0 }
        }

        private func publishStats(status: String, portConflict: Bool, force: Bool) {
            let now = ProcessInfo.processInfo.systemUptime
            guard force || status != lastReportedStatus || (now - lastStatsPublish) >= 0.6 else { return }
            lastReportedStatus = status
            lastStatsPublish = now
            recentSendTimes.removeAll { now - $0 > 2.0 }
            let canAccept = !closed && !governor.isInCooldown(at: now) && (!isSevenInch || (kcp?.canAcceptFrame ?? false))
            let stats = DisplayStats(
                isRunning: !closed,
                dashboardConnected: !closed && pacer.isDashboardAlive(at: now, timeout: 4.0),
                statusMessage: status,
                portConflictDetected: portConflict,
                rttMs: pacer.smoothedRTTMs,
                actualFPS: Double(recentSendTimes.count) / 2.0,
                framesSent: framesSent,
                skippedCongestionFrames: UInt64(max(0, governor.skippedCongestionFrames))
            )
            onStats(stats, canAccept)
        }

        func close() {
            guard !closed else { return }
            closed = true
            timer?.cancel()
            timer = nil
            if isJPEG {
                try? controlSocket?.send(jpegPacketizer.bye(timestamp: jpegTimestamp, unixMilliseconds: Self.millisecondsUInt64(from: Date().timeIntervalSince1970)))
            } else {
                try? controlSocket?.send(NinebotH264Packetizer.bye)
            }
            controlSocket?.close()
            controlSocket = nil
            kcp = nil
            videoSocket?.close()
            videoSocket = nil
            encoder?.invalidate()
            encoder = nil
        }

        private static func millisecondsUInt64(from seconds: TimeInterval) -> UInt64 {
            guard seconds.isFinite, seconds >= 0 else { return 0 }
            let clampedSeconds = min(seconds, Double(UInt64.max / 2_000))
            return UInt64(clampedSeconds * 1_000.0)
        }

        private static func millisecondsUInt32(from seconds: TimeInterval) -> UInt32 {
            UInt32(truncatingIfNeeded: millisecondsUInt64(from: seconds))
        }
    }
}
