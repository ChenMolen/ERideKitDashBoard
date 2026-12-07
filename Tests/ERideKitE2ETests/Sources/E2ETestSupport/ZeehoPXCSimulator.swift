import Darwin
import Foundation
import Network
import PluginDisplayZeeho

/// Errors thrown by `ZeehoUDPProbeResponder` and `ZeehoReverseTCPPeer`.
public enum ZeehoPXCSimulatorError: Error, LocalizedError, Equatable, Sendable {
    case socketFailed(String, Int32)
    case invalidPort(UInt16)
    case timeout(String)
    case transportError(String)
    case invalidFrame(String)
    case closed

    public var errorDescription: String? {
        switch self {
        case .socketFailed(let op, let code):
            return "Zeeho simulator socket error (\(op)): \(String(cString: strerror(code))) (\(code))"
        case .invalidPort(let port):
            return "Invalid Zeeho simulator port: \(port)"
        case .timeout(let detail):
            return "Zeeho simulator timeout: \(detail)"
        case .transportError(let detail):
            return "Zeeho simulator transport error: \(detail)"
        case .invalidFrame(let detail):
            return "Zeeho simulator invalid frame: \(detail)"
        case .closed:
            return "Zeeho simulator closed"
        }
    }
}

/// Loopback UDP responder for `ZeehoDisplayPlugin` `0x0001` discovery/reachability probes.
public final class ZeehoUDPProbeResponder: @unchecked Sendable {
    public enum ReplyBehavior: Equatable, Sendable {
        case validAck(hwCaps: UInt16 = 0x0003)
        case badStatus(UInt8)
        case wrongNonce
        case malformedBytes([UInt8])
        case silent
    }

    public let actualPort: UInt16

    private let lock = NSLock()
    private let pollQueue = DispatchQueue(label: "com.eridekit.e2e.zeeho.udp_probe", qos: .userInitiated)
    private var descriptor: Int32
    private var behavior: ReplyBehavior
    private var pollTimer: DispatchSourceTimer?
    private var _receivedRequests: [ZeehoProbeRequest] = []
    private var _receivedRawDatagrams: [Data] = []
    private var _repliesSent: Int = 0

    public init(port: UInt16 = 0, behavior: ReplyBehavior = .validAck()) throws {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else {
            throw ZeehoPXCSimulatorError.socketFailed("socket", errno)
        }
        var reuseAddr: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuseAddr, socklen_t(MemoryLayout.size(ofValue: reuseAddr)))
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout.size(ofValue: noSigPipe)))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        _ = inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)

        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindRes == 0 else {
            let code = errno
            Darwin.close(fd)
            throw ZeehoPXCSimulatorError.socketFailed("bind", code)
        }

        let flags = fcntl(fd, F_GETFL, 0)
        if flags >= 0 {
            _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        }

        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameRes = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &boundLen)
            }
        }

        self.actualPort = nameRes == 0 ? UInt16(bigEndian: boundAddr.sin_port) : port
        self.descriptor = fd
        self.behavior = behavior
        startPolling()
    }

    deinit {
        stop()
    }

    public var replyBehavior: ReplyBehavior {
        get { lock.withLock { behavior } }
        set { lock.withLock { behavior = newValue } }
    }

    public var receivedRequests: [ZeehoProbeRequest] {
        lock.withLock { _receivedRequests }
    }

    public var receivedRawDatagrams: [Data] {
        lock.withLock { _receivedRawDatagrams }
    }

    public var repliesSent: Int {
        lock.withLock { _repliesSent }
    }

    public func stop() {
        let timer = lock.withLock { () -> DispatchSourceTimer? in
            let t = pollTimer
            pollTimer = nil
            descriptor = -1
            return t
        }
        timer?.cancel()
    }

    private func startPolling() {
        let fdToClose = descriptor
        let timer = DispatchSource.makeTimerSource(queue: pollQueue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(2), leeway: .milliseconds(1))
        timer.setEventHandler { [weak self] in
            self?.pollOnce()
        }
        timer.setCancelHandler {
            if fdToClose >= 0 {
                Darwin.close(fdToClose)
            }
        }
        lock.withLock { pollTimer = timer }
        timer.resume()
    }

    private func pollOnce() {
        var buffer = [UInt8](repeating: 0, count: 4096)
        var srcAddr = sockaddr_in()
        var srcLen = socklen_t(MemoryLayout<sockaddr_in>.size)

        while true {
            let (fd, currentBehavior) = lock.withLock { (descriptor, behavior) }
            guard fd >= 0 else { return }

            let count = withUnsafeMutablePointer(to: &srcAddr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.recvfrom(fd, &buffer, buffer.count, MSG_DONTWAIT, $0, &srcLen)
                }
            }
            if count <= 0 {
                return
            }

            let datagram = Data(buffer.prefix(count))
            lock.withLock { _receivedRawDatagrams.append(datagram) }

            guard let frame = try? ZeehoPXCProtocol.decodeFrame(datagram),
                  frame.commandID == ZeehoPXCCommandID.probeDiscovery.rawValue,
                  let req = ZeehoPXCProtocol.decodeProbeRequest(frame.payload) else {
                continue
            }
            lock.withLock { _receivedRequests.append(req) }

            let replyData: Data?
            switch currentBehavior {
            case .validAck(let hwCaps):
                replyData = ZeehoPXCProtocol.encodeProbeReply(
                    ZeehoProbeReply(status: 0, hwCaps: hwCaps, dashIPv4: "127.0.0.1", nonce: req.nonce)
                )
            case .badStatus(let status):
                replyData = ZeehoPXCProtocol.encodeProbeReply(
                    ZeehoProbeReply(status: status, hwCaps: 0x0001, dashIPv4: "127.0.0.1", nonce: req.nonce)
                )
            case .wrongNonce:
                replyData = ZeehoPXCProtocol.encodeProbeReply(
                    ZeehoProbeReply(status: 0, hwCaps: 0x0001, dashIPv4: "127.0.0.1", nonce: req.nonce &+ 1)
                )
            case .malformedBytes(let raw):
                replyData = Data(raw)
            case .silent:
                replyData = nil
            }

            if let replyData {
                let bytes = [UInt8](replyData)
                let sent = bytes.withUnsafeBytes { raw in
                    withUnsafePointer(to: &srcAddr) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { addrPtr in
                            Darwin.sendto(fd, raw.baseAddress, bytes.count, 0, addrPtr, srcLen)
                        }
                    }
                }
                if sent == bytes.count {
                    lock.withLock { _repliesSent += 1 }
                }
            }
        }
    }
}

/// Loopback reverse-TCP dashboard peer simulator driving `ZeehoDisplayPlugin` over `NWConnection`.
public final class ZeehoReverseTCPPeer: @unchecked Sendable {
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let lock = NSLock()
    private let assembler = ZeehoPXCFrameAssembler()

    private var isReady = false
    private var isClosed = false
    private var receiveStarted = false
    private var terminalError: Error?
    private var readyFrames: [ZeehoPXCFrame] = []

    private var connectWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []
    private var frameWaiters: [(id: UUID, continuation: CheckedContinuation<ZeehoPXCFrame, Error>)] = []

    private var _decryptedHUID: String?

    private init(nwPort: NWEndpoint.Port) {
        self.queue = DispatchQueue(label: "com.eridekit.e2e.zeeho.tcp.\(UUID().uuidString)")
        let conn = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
        self.connection = conn
        conn.stateUpdateHandler = { [weak self] state in
            self?.handleStateChange(state)
        }
        conn.start(queue: queue)
    }

    deinit {
        close()
    }

    public var decryptedHUID: String? {
        lock.withLock { _decryptedHUID }
    }

    public static func connect(port: UInt16, timeout: TimeInterval = 5.0) async throws -> ZeehoReverseTCPPeer {
        guard port > 0, let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw ZeehoPXCSimulatorError.invalidPort(port)
        }
        let peer = ZeehoReverseTCPPeer(nwPort: nwPort)
        do {
            try await peer.waitUntilReady(timeout: timeout)
            return peer
        } catch {
            peer.close()
            throw error
        }
    }

    public func waitUntilReady(timeout: TimeInterval = 5.0) async throws {
        if Task.isCancelled { throw CancellationError() }

        enum Fast { case ready, fail(Error), wait }
        let fast: Fast = lock.withLock {
            if isReady { return .ready }
            if let err = terminalError { return .fail(err) }
            if isClosed { return .fail(ZeehoPXCSimulatorError.closed) }
            return .wait
        }
        switch fast {
        case .ready: return
        case .fail(let err): throw err
        case .wait: break
        }

        let waitID = UUID()
        let timeoutTask = Task { [weak self] in
            let nanos = UInt64(max(0.05, timeout) * 1_000_000_000)
            do { try await Task.sleep(nanoseconds: nanos) } catch { return }
            guard !Task.isCancelled else { return }
            self?.failConnectWaiter(id: waitID, error: ZeehoPXCSimulatorError.timeout("Reverse-TCP connect timed out"))
        }
        defer { timeoutTask.cancel() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                lock.lock()
                if isReady {
                    lock.unlock(); cont.resume(); return
                }
                if let err = terminalError {
                    lock.unlock(); cont.resume(throwing: err); return
                }
                if isClosed {
                    lock.unlock(); cont.resume(throwing: ZeehoPXCSimulatorError.closed); return
                }
                connectWaiters.append((waitID, cont))
                lock.unlock()
            }
        } onCancel: {
            failConnectWaiter(id: waitID, error: CancellationError())
        }
    }

    public func sendRawBytes(_ data: Data) async throws {
        let closed = lock.withLock { isClosed }
        guard !closed else { throw ZeehoPXCSimulatorError.closed }
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: ZeehoPXCSimulatorError.transportError(error.localizedDescription))
                } else {
                    cont.resume()
                }
            })
        }
    }

    public func receiveFrame(timeout: TimeInterval = 5.0) async throws -> ZeehoPXCFrame {
        if Task.isCancelled { throw CancellationError() }

        enum Fast { case frame(ZeehoPXCFrame), fail(Error), wait }
        let fast: Fast = lock.withLock {
            if !readyFrames.isEmpty { return .frame(readyFrames.removeFirst()) }
            if let err = terminalError { return .fail(err) }
            if isClosed { return .fail(ZeehoPXCSimulatorError.closed) }
            return .wait
        }
        switch fast {
        case .frame(let f): return f
        case .fail(let err): throw err
        case .wait: break
        }

        let waitID = UUID()
        let timeoutTask = Task { [weak self] in
            let nanos = UInt64(max(0.05, timeout) * 1_000_000_000)
            do { try await Task.sleep(nanoseconds: nanos) } catch { return }
            guard !Task.isCancelled else { return }
            self?.failFrameWaiter(id: waitID, error: ZeehoPXCSimulatorError.timeout("No PXC frame received within \(timeout)s"))
        }
        defer { timeoutTask.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.lock()
                if !readyFrames.isEmpty {
                    let f = readyFrames.removeFirst()
                    lock.unlock(); cont.resume(returning: f); return
                }
                if let err = terminalError {
                    lock.unlock(); cont.resume(throwing: err); return
                }
                if isClosed {
                    lock.unlock(); cont.resume(throwing: ZeehoPXCSimulatorError.closed); return
                }
                frameWaiters.append((waitID, cont))
                lock.unlock()
            }
        } onCancel: {
            failFrameWaiter(id: waitID, error: CancellationError())
        }
    }

    public func receiveFrame(matchingCommand commandID: ZeehoPXCCommandID, timeout: TimeInterval = 5.0) async throws -> ZeehoPXCFrame {
        let deadline = Date().addingTimeInterval(max(0.05, timeout))
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else {
                throw ZeehoPXCSimulatorError.timeout("Timed out waiting for PXC command \(commandID)")
            }
            let frame = try await receiveFrame(timeout: remaining)
            if frame.commandID == commandID.rawValue {
                return frame
            }
        }
    }

    /// Drives the `0x0002` RSA-2048 challenge/response/ack handshake and returns the decrypted HUID string.
    @discardableResult
    public func performAuthHandshake(timeout: TimeInterval = 5.0) async throws -> String {
        let keypair = try ZeehoPXCIdentityManager.generateEphemeralRSA2048Keypair()
        let challenge = ZeehoPXCProtocol.encodeAuthChallenge(publicKeyDER: [UInt8](keypair.publicKeyDER))
        try await sendRawBytes(challenge)

        let replyFrame = try await receiveFrame(matchingCommand: .authHandshake, timeout: timeout)
        guard let msg = ZeehoPXCProtocol.decodeAuthMessage(replyFrame.payload),
              case .response(let encryptedHUID) = msg else {
            throw ZeehoPXCSimulatorError.invalidFrame("Expected 0x0002 auth response")
        }

        let plainData = try ZeehoPXCIdentityManager.decryptPKCS1(Data(encryptedHUID), with: keypair.privateKey)
        guard let huid = String(data: plainData, encoding: .utf8), !huid.isEmpty else {
            throw ZeehoPXCSimulatorError.invalidFrame("Decrypted HUID is not valid UTF-8")
        }
        lock.withLock { _decryptedHUID = huid }

        try await sendRawBytes(ZeehoPXCProtocol.encodeAuthAck(status: 0))
        return huid
    }

    /// Sends `0x0003` heartbeat and returns the echoed payload.
    @discardableResult
    public func sendHeartbeat(timestampMs: UInt32, sequence: UInt32, timeout: TimeInterval = 5.0) async throws -> ZeehoHeartbeatPayload {
        let packet = ZeehoPXCProtocol.encodeHeartbeat(ZeehoHeartbeatPayload(timestampMs: timestampMs, sequence: sequence))
        try await sendRawBytes(packet)
        let frame = try await receiveFrame(matchingCommand: .heartbeat, timeout: timeout)
        guard let hb = ZeehoPXCProtocol.decodeHeartbeat(frame.payload) else {
            throw ZeehoPXCSimulatorError.invalidFrame("Invalid heartbeat echo payload")
        }
        return hb
    }

    /// Sends `0x0010` capability negotiation and returns the echoed capability ack.
    @discardableResult
    public func sendCapability(_ cap: ZeehoCapabilityPayload, timeout: TimeInterval = 5.0) async throws -> ZeehoCapabilityPayload {
        try await sendRawBytes(ZeehoPXCProtocol.encodeCapability(cap))
        let frame = try await receiveFrame(matchingCommand: .capabilityNegotiation, timeout: timeout)
        guard let ack = ZeehoPXCProtocol.decodeCapability(frame.payload) else {
            throw ZeehoPXCSimulatorError.invalidFrame("Invalid capability ack payload")
        }
        return ack
    }

    /// Sends `0x0072` pull request and decodes the returned `ZeehoFramePullResponse`.
    public func pullFrame(
        frameSeq: UInt32,
        flags: UInt8 = 0,
        timeout: TimeInterval = 5.0
    ) async throws -> ZeehoFramePullResponse {
        try await sendRawBytes(ZeehoPXCProtocol.encodeFramePullRequest(ZeehoFramePullRequest(frameSeq: frameSeq, flags: flags)))
        let frame = try await receiveFrame(matchingCommand: .framePull, timeout: timeout)
        guard let resp = ZeehoPXCProtocol.decodeFramePullResponse(frame.payload) else {
            throw ZeehoPXCSimulatorError.invalidFrame("Invalid 0x0072 frame pull response")
        }
        return resp
    }

    public func close() {
        let (cw, fw) = lock.withLock { () -> ([CheckedContinuation<Void, Error>], [CheckedContinuation<ZeehoPXCFrame, Error>]) in
            if isClosed { return ([], []) }
            isClosed = true
            let cList = connectWaiters.map(\.continuation)
            let fList = frameWaiters.map(\.continuation)
            connectWaiters.removeAll()
            frameWaiters.removeAll()
            return (cList, fList)
        }
        connection.cancel()
        for cont in cw { cont.resume(throwing: ZeehoPXCSimulatorError.closed) }
        for cont in fw { cont.resume(throwing: ZeehoPXCSimulatorError.closed) }
    }

    // MARK: - Internal Transport

    private func handleStateChange(_ state: NWConnection.State) {
        switch state {
        case .ready:
            let waitersToResume: [CheckedContinuation<Void, Error>] = lock.withLock {
                if isClosed || receiveStarted { return [] }
                isReady = true
                receiveStarted = true
                let list = connectWaiters.map(\.continuation)
                connectWaiters.removeAll()
                return list
            }
            for cont in waitersToResume { cont.resume() }
            receiveLoop()

        case .failed(let error):
            finishWithFailure(ZeehoPXCSimulatorError.transportError(error.localizedDescription))

        case .cancelled:
            finishWithFailure(ZeehoPXCSimulatorError.closed)

        default:
            break
        }
    }

    private func receiveLoop() {
        let closed = lock.withLock { isClosed }
        guard !closed else { return }

        connection.receive(minimumIncompleteLength: 1, maximumLength: 262_144) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.appendAndProcess(data)
            }
            if let error {
                self.finishWithFailure(ZeehoPXCSimulatorError.transportError(error.localizedDescription))
                return
            }
            if isComplete {
                self.finishWithFailure(ZeehoPXCSimulatorError.closed)
                return
            }
            self.receiveLoop()
        }
    }

    private func appendAndProcess(_ data: Data) {
        let frames = lock.withLock { () -> [ZeehoPXCFrame] in
            guard !isClosed else { return [] }
            return assembler.feed(data)
        }
        guard !frames.isEmpty else { return }

        var pending = frames
        var deliveries: [(CheckedContinuation<ZeehoPXCFrame, Error>, ZeehoPXCFrame)] = []
        lock.withLock {
            while !pending.isEmpty && !frameWaiters.isEmpty {
                let waiter = frameWaiters.removeFirst()
                let f = pending.removeFirst()
                deliveries.append((waiter.continuation, f))
            }
            if !pending.isEmpty {
                readyFrames.append(contentsOf: pending)
                if readyFrames.count > 64 {
                    readyFrames.removeFirst(readyFrames.count - 64)
                }
            }
        }
        for (cont, f) in deliveries {
            cont.resume(returning: f)
        }
    }

    private func failConnectWaiter(id: UUID, error: Error) {
        let cont: CheckedContinuation<Void, Error>? = lock.withLock {
            guard let idx = connectWaiters.firstIndex(where: { $0.id == id }) else { return nil }
            return connectWaiters.remove(at: idx).continuation
        }
        cont?.resume(throwing: error)
    }

    private func failFrameWaiter(id: UUID, error: Error) {
        let cont: CheckedContinuation<ZeehoPXCFrame, Error>? = lock.withLock {
            guard let idx = frameWaiters.firstIndex(where: { $0.id == id }) else { return nil }
            return frameWaiters.remove(at: idx).continuation
        }
        cont?.resume(throwing: error)
    }

    private func finishWithFailure(_ error: Error) {
        let (cw, fw) = lock.withLock { () -> ([CheckedContinuation<Void, Error>], [CheckedContinuation<ZeehoPXCFrame, Error>]) in
            if !isClosed && terminalError == nil {
                terminalError = error
            }
            let cList = connectWaiters.map(\.continuation)
            let fList = frameWaiters.map(\.continuation)
            connectWaiters.removeAll()
            frameWaiters.removeAll()
            return (cList, fList)
        }
        for cont in cw { cont.resume(throwing: error) }
        for cont in fw { cont.resume(throwing: error) }
    }
}
