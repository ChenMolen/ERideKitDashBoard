import CryptoKit
import Darwin
import Foundation
import Network

/// Errors thrown by `PortConflictBinder` and `WebSocketClientHelper`.
public enum WebSocketClientHelperError: Error, LocalizedError, Equatable, Sendable {
    case bindFailed(port: UInt16, errnoCode: Int32)
    case invalidPort(UInt16)
    case invalidHandshake(String)
    case acceptKeyMismatch(expected: String, actual: String)
    case timeout(String)
    case transportError(String)
    case protocolError(String)
    case closed

    public var errorDescription: String? {
        switch self {
        case .bindFailed(let port, let code):
            return "Failed to bind conflict socket on 127.0.0.1:\(port): \(String(cString: strerror(code))) (\(code))"
        case .invalidPort(let port):
            return "Invalid loopback port: \(port)"
        case .invalidHandshake(let detail):
            return "WebSocket handshake failed: \(detail)"
        case .acceptKeyMismatch(let expected, let actual):
            return "Sec-WebSocket-Accept mismatch (expected \(expected), got \(actual))"
        case .timeout(let detail):
            return "WebSocket client timeout: \(detail)"
        case .transportError(let detail):
            return "WebSocket transport error: \(detail)"
        case .protocolError(let detail):
            return "WebSocket protocol error: \(detail)"
        case .closed:
            return "WebSocket connection closed"
        }
    }
}

/// Synchronously binds `127.0.0.1:<port>` (`0` for ephemeral) with `SO_REUSEADDR = 0` so
/// `OpenCastDisplayPlugin` or `ZeehoDisplayPlugin` deterministically detects `portConflictDetected == true`.
public final class PortConflictBinder: @unchecked Sendable {
    public let actualPort: UInt16

    private let lock = NSLock()
    private var descriptor: Int32

    public init(port: UInt16 = 0) throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else {
            throw WebSocketClientHelperError.bindFailed(port: port, errnoCode: errno)
        }

        var reuseAddr: Int32 = 0
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuseAddr, socklen_t(MemoryLayout.size(ofValue: reuseAddr)))
        var noSigPipe: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSigPipe, socklen_t(MemoryLayout.size(ofValue: noSigPipe)))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        _ = inet_pton(AF_INET, "127.0.0.1", &addr.sin_addr)

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bindResult == 0 else {
            let code = errno
            Darwin.close(fd)
            throw WebSocketClientHelperError.bindFailed(port: port, errnoCode: code)
        }

        guard Darwin.listen(fd, 4) == 0 else {
            let code = errno
            Darwin.close(fd)
            throw WebSocketClientHelperError.bindFailed(port: port, errnoCode: code)
        }

        var boundAddr = sockaddr_in()
        var boundLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &boundLen)
            }
        }
        self.actualPort = nameResult == 0 ? UInt16(bigEndian: boundAddr.sin_port) : port
        self.descriptor = fd
    }

    deinit {
        release()
    }

    public var isBound: Bool {
        lock.withLock { descriptor >= 0 }
    }

    public func release() {
        let fd: Int32 = lock.withLock {
            let current = descriptor
            descriptor = -1
            return current
        }
        if fd >= 0 {
            Darwin.close(fd)
        }
    }
}

/// Decoded RFC 6455 WebSocket frame received from a loopback server.
public struct WebSocketClientFrame: Equatable, Sendable {
    public let fin: Bool
    public let opcode: UInt8
    public let payload: Data

    public init(fin: Bool, opcode: UInt8, payload: Data) {
        self.fin = fin
        self.opcode = opcode
        self.payload = payload
    }

    public var isBinary: Bool { opcode == 0x02 }
    public var isClose: Bool { opcode == 0x08 }
    public var isPing: Bool { opcode == 0x09 }
    public var isPong: Bool { opcode == 0x0A }
}

/// RFC 6455 loopback WebSocket client built on `NWConnection` (`127.0.0.1:<port>`).
public final class WebSocketClientHelper: @unchecked Sendable {
    public static let rfc6455GUID = "258EAFA5-E914-47DA-95CA-C5AB0DC85B11"

    private let port: UInt16
    private let path: String
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let lock = NSLock()

    private let clientKey: String
    private let expectedAcceptKey: String

    private var buffer: [UInt8] = []
    private var handshakeComplete = false
    private var handshakeResponseHeaders: [String: String] = [:]
    private var readyFrames: [WebSocketClientFrame] = []
    private var terminalError: Error?
    private var isClosed = false
    private var receiveStarted = false

    private var handshakeWaiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []
    private var frameWaiters: [(id: UUID, continuation: CheckedContinuation<WebSocketClientFrame, Error>)] = []

    private init(port: UInt16, nwPort: NWEndpoint.Port, path: String, clientKey: String) {
        self.port = port
        self.path = path
        self.clientKey = clientKey
        let acceptDigest = Insecure.SHA1.hash(data: Data((clientKey + Self.rfc6455GUID).utf8))
        self.expectedAcceptKey = Data(acceptDigest).base64EncodedString()
        self.queue = DispatchQueue(label: "com.eridekit.e2e.ws.\(UUID().uuidString)")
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

    public static func computeAcceptKey(for key: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data((key + rfc6455GUID).utf8))
        return Data(digest).base64EncodedString()
    }

    public static func makeRandomKeyBase64() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        for idx in bytes.indices {
            bytes[idx] = UInt8.random(in: 0...UInt8.max)
        }
        return Data(bytes).base64EncodedString()
    }

    public static func connect(
        port: UInt16,
        path: String = "/ws",
        clientKey: String? = nil,
        timeout: TimeInterval = 5.0
    ) async throws -> WebSocketClientHelper {
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        guard port > 0, let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw WebSocketClientHelperError.invalidPort(port)
        }
        let key = clientKey ?? makeRandomKeyBase64()
        let client = WebSocketClientHelper(port: port, nwPort: nwPort, path: normalizedPath, clientKey: key)
        do {
            try await client.waitForHandshake(timeout: timeout)
            return client
        } catch {
            client.close()
            throw error
        }
    }

    public var responseHeaders: [String: String] {
        lock.withLock { handshakeResponseHeaders }
    }

    public func waitForHandshake(timeout: TimeInterval = 5.0) async throws {
        if Task.isCancelled {
            throw CancellationError()
        }

        enum FastResult {
            case ready
            case failure(Error)
            case wait
        }
        let fast: FastResult = lock.withLock {
            if handshakeComplete { return .ready }
            if let err = terminalError { return .failure(err) }
            if isClosed { return .failure(WebSocketClientHelperError.closed) }
            return .wait
        }
        switch fast {
        case .ready:
            return
        case .failure(let err):
            throw err
        case .wait:
            break
        }

        let waitID = UUID()
        let timeoutTask = Task { [weak self] in
            let nanos = UInt64(max(0.05, timeout) * 1_000_000_000)
            do {
                try await Task.sleep(nanoseconds: nanos)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.failHandshakeWaiter(id: waitID, error: WebSocketClientHelperError.timeout("WebSocket upgrade timed out after \(timeout)s"))
        }
        defer { timeoutTask.cancel() }

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    cont.resume(throwing: CancellationError())
                    return
                }
                if handshakeComplete {
                    lock.unlock()
                    cont.resume()
                    return
                }
                if let err = terminalError {
                    lock.unlock()
                    cont.resume(throwing: err)
                    return
                }
                if isClosed {
                    lock.unlock()
                    cont.resume(throwing: WebSocketClientHelperError.closed)
                    return
                }
                handshakeWaiters.append((waitID, cont))
                lock.unlock()
            }
        } onCancel: {
            failHandshakeWaiter(id: waitID, error: CancellationError())
        }
    }

    public func receiveFrame(timeout: TimeInterval = 5.0) async throws -> WebSocketClientFrame {
        if Task.isCancelled {
            throw CancellationError()
        }

        enum FastResult {
            case frame(WebSocketClientFrame)
            case failure(Error)
            case wait
        }
        let fast: FastResult = lock.withLock {
            if !readyFrames.isEmpty { return .frame(readyFrames.removeFirst()) }
            if let err = terminalError { return .failure(err) }
            if isClosed { return .failure(WebSocketClientHelperError.closed) }
            return .wait
        }
        switch fast {
        case .frame(let frame):
            return frame
        case .failure(let err):
            throw err
        case .wait:
            break
        }

        let waitID = UUID()
        let timeoutTask = Task { [weak self] in
            let nanos = UInt64(max(0.05, timeout) * 1_000_000_000)
            do {
                try await Task.sleep(nanoseconds: nanos)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            self?.failFrameWaiter(id: waitID, error: WebSocketClientHelperError.timeout("No WebSocket frame within \(timeout)s"))
        }
        defer { timeoutTask.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    cont.resume(throwing: CancellationError())
                    return
                }
                if !readyFrames.isEmpty {
                    let frame = readyFrames.removeFirst()
                    lock.unlock()
                    cont.resume(returning: frame)
                    return
                }
                if let err = terminalError {
                    lock.unlock()
                    cont.resume(throwing: err)
                    return
                }
                if isClosed {
                    lock.unlock()
                    cont.resume(throwing: WebSocketClientHelperError.closed)
                    return
                }
                frameWaiters.append((waitID, cont))
                lock.unlock()
            }
        } onCancel: {
            failFrameWaiter(id: waitID, error: CancellationError())
        }
    }

    public func receiveBinaryFrame(timeout: TimeInterval = 5.0) async throws -> WebSocketClientFrame {
        let deadline = Date().addingTimeInterval(max(0.05, timeout))
        while true {
            let remaining = deadline.timeIntervalSinceNow
            guard remaining > 0 else {
                throw WebSocketClientHelperError.timeout("No binary WebSocket frame within \(timeout)s")
            }
            let frame = try await receiveFrame(timeout: remaining)
            if frame.isBinary {
                return frame
            }
            if frame.isClose {
                throw WebSocketClientHelperError.closed
            }
        }
    }

    public func sendPing(payload: Data = Data()) async throws {
        try await sendMaskedClientFrame(opcode: 0x09, payload: [UInt8](payload.prefix(125)))
    }

    public func sendClose(code: UInt16 = 1000, reason: String = "") async throws {
        var payload: [UInt8] = [UInt8((code >> 8) & 0xFF), UInt8(code & 0xFF)]
        if !reason.isEmpty {
            payload.append(contentsOf: Array(reason.utf8).prefix(123))
        }
        try await sendMaskedClientFrame(opcode: 0x08, payload: payload)
    }

    public func sendMaskedClientFrame(opcode: UInt8, payload: [UInt8], fin: Bool = true) async throws {
        let closed = lock.withLock { isClosed }
        guard !closed else { throw WebSocketClientHelperError.closed }

        let encoded = Self.encodeMaskedClientFrame(opcode: opcode, payload: payload, fin: fin)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            connection.send(content: encoded, completion: .contentProcessed { error in
                if let error {
                    cont.resume(throwing: WebSocketClientHelperError.transportError(error.localizedDescription))
                } else {
                    cont.resume()
                }
            })
        }
    }

    public static func encodeMaskedClientFrame(
        opcode: UInt8,
        payload: [UInt8],
        fin: Bool = true,
        maskKey: [UInt8]? = nil
    ) -> Data {
        var out: [UInt8] = [(fin ? 0x80 : 0x00) | (opcode & 0x0F)]
        let len = payload.count
        if len <= 125 {
            out.append(0x80 | UInt8(len))
        } else if len <= 65_535 {
            out.append(contentsOf: [0x80 | 126, UInt8((len >> 8) & 0xFF), UInt8(len & 0xFF)])
        } else {
            out.append(0x80 | 127)
            let len64 = UInt64(len)
            for shift in stride(from: 56, through: 0, by: -8) {
                out.append(UInt8((len64 >> shift) & 0xFF))
            }
        }
        let mask: [UInt8]
        if let maskKey, maskKey.count == 4 {
            mask = maskKey
        } else {
            mask = [
                UInt8.random(in: 0...UInt8.max),
                UInt8.random(in: 0...UInt8.max),
                UInt8.random(in: 0...UInt8.max),
                UInt8.random(in: 0...UInt8.max),
            ]
        }
        out.append(contentsOf: mask)
        for idx in payload.indices {
            out.append(payload[idx] ^ mask[idx & 3])
        }
        return Data(out)
    }

    public func close() {
        let (hWaiters, fWaiters) = lock.withLock { () -> ([CheckedContinuation<Void, Error>], [CheckedContinuation<WebSocketClientFrame, Error>]) in
            if isClosed { return ([], []) }
            isClosed = true
            let hw = handshakeWaiters.map(\.continuation)
            let fw = frameWaiters.map(\.continuation)
            handshakeWaiters.removeAll()
            frameWaiters.removeAll()
            return (hw, fw)
        }
        connection.cancel()
        for cont in hWaiters {
            cont.resume(throwing: WebSocketClientHelperError.closed)
        }
        for cont in fWaiters {
            cont.resume(throwing: WebSocketClientHelperError.closed)
        }
    }

    // MARK: - Connection & RFC 6455 Framing

    private func handleStateChange(_ state: NWConnection.State) {
        switch state {
        case .ready:
            let shouldStart = lock.withLock { () -> Bool in
                if isClosed || receiveStarted { return false }
                receiveStarted = true
                return true
            }
            guard shouldStart else { return }

            let upgradeRequest =
                "GET \(path) HTTP/1.1\r\n" +
                "Host: 127.0.0.1:\(port)\r\n" +
                "Upgrade: websocket\r\n" +
                "Connection: Upgrade\r\n" +
                "Sec-WebSocket-Key: \(clientKey)\r\n" +
                "Sec-WebSocket-Version: 13\r\n\r\n"
            connection.send(content: Data(upgradeRequest.utf8), completion: .contentProcessed { [weak self] error in
                if let error {
                    self?.finishWithFailure(WebSocketClientHelperError.transportError(error.localizedDescription))
                }
            })
            receiveLoop()

        case .failed(let error):
            finishWithFailure(WebSocketClientHelperError.transportError(error.localizedDescription))

        case .cancelled:
            finishWithFailure(WebSocketClientHelperError.closed)

        default:
            break
        }
    }

    private func receiveLoop() {
        let closed = lock.withLock { isClosed }
        guard !closed else { return }

        connection.receive(minimumIncompleteLength: 1, maximumLength: 131_072) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.appendAndProcess(data)
            }
            if let error {
                self.finishWithFailure(WebSocketClientHelperError.transportError(error.localizedDescription))
                return
            }
            if isComplete {
                self.finishWithFailure(WebSocketClientHelperError.closed)
                return
            }
            self.receiveLoop()
        }
    }

    private func appendAndProcess(_ data: Data) {
        var handshakeToResume: [CheckedContinuation<Void, Error>] = []
        var parsedFrames: [WebSocketClientFrame] = []
        var failureToReport: Error?

        lock.lock()
        if !isClosed && terminalError == nil {
            buffer.append(contentsOf: [UInt8](data))
            do {
                if !handshakeComplete {
                    if try parseUpgradeResponseLocked() {
                        handshakeComplete = true
                        handshakeToResume = handshakeWaiters.map(\.continuation)
                        handshakeWaiters.removeAll()
                    }
                }
                if handshakeComplete {
                    while let frame = try decodeNextServerFrameLocked() {
                        parsedFrames.append(frame)
                    }
                }
            } catch {
                failureToReport = error
            }
        }

        if let failure = failureToReport {
            if terminalError == nil {
                terminalError = failure
            }
            let hw = handshakeWaiters.map(\.continuation)
            let fw = frameWaiters.map(\.continuation)
            handshakeWaiters.removeAll()
            frameWaiters.removeAll()
            lock.unlock()
            connection.cancel()
            for cont in hw { cont.resume(throwing: failure) }
            for cont in fw { cont.resume(throwing: failure) }
            return
        }

        var frameDeliveries: [(CheckedContinuation<WebSocketClientFrame, Error>, WebSocketClientFrame)] = []
        if !parsedFrames.isEmpty {
            while !parsedFrames.isEmpty && !frameWaiters.isEmpty {
                let waiter = frameWaiters.removeFirst()
                let frame = parsedFrames.removeFirst()
                frameDeliveries.append((waiter.continuation, frame))
            }
            if !parsedFrames.isEmpty {
                readyFrames.append(contentsOf: parsedFrames)
                if readyFrames.count > 32 {
                    readyFrames.removeFirst(readyFrames.count - 32)
                }
            }
        }
        lock.unlock()

        for cont in handshakeToResume {
            cont.resume()
        }
        for (cont, frame) in frameDeliveries {
            cont.resume(returning: frame)
        }
    }

    private func parseUpgradeResponseLocked() throws -> Bool {
        guard buffer.count >= 4 else { return false }
        var headerEnd: Int?
        for idx in 0...(buffer.count - 4) {
            if buffer[idx] == 0x0D && buffer[idx + 1] == 0x0A && buffer[idx + 2] == 0x0D && buffer[idx + 3] == 0x0A {
                headerEnd = idx
                break
            }
        }
        guard let end = headerEnd else {
            if buffer.count > 32_768 {
                throw WebSocketClientHelperError.invalidHandshake("HTTP upgrade response exceeded 32 KiB")
            }
            return false
        }

        let headerBytes = Array(buffer[0..<end])
        buffer.removeFirst(end + 4)

        guard let headerText = String(bytes: headerBytes, encoding: .utf8)
            ?? String(bytes: headerBytes, encoding: .isoLatin1) else {
            throw WebSocketClientHelperError.invalidHandshake("Non-UTF8 upgrade response")
        }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let statusLine = lines.first, !statusLine.isEmpty else {
            throw WebSocketClientHelperError.invalidHandshake("Empty status line")
        }
        let tokens = statusLine.split(separator: " ", omittingEmptySubsequences: true)
        guard tokens.count >= 2, tokens[0].uppercased().hasPrefix("HTTP/1."), tokens[1] == "101" else {
            throw WebSocketClientHelperError.invalidHandshake("Expected 101 Switching Protocols, got: \(statusLine)")
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let val = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[key] = val
        }

        guard headers["upgrade"]?.lowercased() == "websocket" else {
            throw WebSocketClientHelperError.invalidHandshake("Missing Upgrade: websocket header")
        }
        guard let actualAccept = headers["sec-websocket-accept"] else {
            throw WebSocketClientHelperError.invalidHandshake("Missing Sec-WebSocket-Accept header")
        }
        guard actualAccept == expectedAcceptKey else {
            throw WebSocketClientHelperError.acceptKeyMismatch(expected: expectedAcceptKey, actual: actualAccept)
        }
        handshakeResponseHeaders = headers
        return true
    }

    private func decodeNextServerFrameLocked() throws -> WebSocketClientFrame? {
        guard buffer.count >= 2 else { return nil }
        let b0 = buffer[0]
        let b1 = buffer[1]
        let fin = (b0 & 0x80) != 0
        if (b0 & 0x70) != 0 {
            throw WebSocketClientHelperError.protocolError("Non-zero RSV bits in server frame")
        }
        let opcode = b0 & 0x0F
        let isMasked = (b1 & 0x80) != 0
        if isMasked {
            throw WebSocketClientHelperError.protocolError("Server-to-client RFC 6455 frame must not be masked")
        }

        let len7 = Int(b1 & 0x7F)
        let headerLen: Int
        let payloadLen: Int
        if len7 <= 125 {
            headerLen = 2
            payloadLen = len7
        } else if len7 == 126 {
            guard buffer.count >= 4 else { return nil }
            headerLen = 4
            payloadLen = (Int(buffer[2]) << 8) | Int(buffer[3])
        } else {
            guard buffer.count >= 10 else { return nil }
            if (buffer[2] & 0x80) != 0 {
                throw WebSocketClientHelperError.protocolError("64-bit WebSocket length MSB must be 0")
            }
            var len64: UInt64 = 0
            for idx in 2..<10 {
                len64 = (len64 << 8) | UInt64(buffer[idx])
            }
            guard len64 <= 8 * 1024 * 1024 else {
                throw WebSocketClientHelperError.protocolError("WebSocket frame exceeds 8 MiB client cap")
            }
            headerLen = 10
            payloadLen = Int(len64)
        }

        let total = headerLen + payloadLen
        guard buffer.count >= total else { return nil }
        let payload = Data(buffer[headerLen..<total])
        buffer.removeFirst(total)
        return WebSocketClientFrame(fin: fin, opcode: opcode, payload: payload)
    }

    private func failHandshakeWaiter(id: UUID, error: Error) {
        let cont: CheckedContinuation<Void, Error>? = lock.withLock {
            guard let idx = handshakeWaiters.firstIndex(where: { $0.id == id }) else { return nil }
            return handshakeWaiters.remove(at: idx).continuation
        }
        cont?.resume(throwing: error)
    }

    private func failFrameWaiter(id: UUID, error: Error) {
        let cont: CheckedContinuation<WebSocketClientFrame, Error>? = lock.withLock {
            guard let idx = frameWaiters.firstIndex(where: { $0.id == id }) else { return nil }
            return frameWaiters.remove(at: idx).continuation
        }
        cont?.resume(throwing: error)
    }

    private func finishWithFailure(_ error: Error) {
        let (hw, fw) = lock.withLock { () -> ([CheckedContinuation<Void, Error>], [CheckedContinuation<WebSocketClientFrame, Error>]) in
            if !isClosed && terminalError == nil {
                terminalError = error
            }
            let hList = handshakeWaiters.map(\.continuation)
            let fList = frameWaiters.map(\.continuation)
            handshakeWaiters.removeAll()
            frameWaiters.removeAll()
            return (hList, fList)
        }
        for cont in hw { cont.resume(throwing: error) }
        for cont in fw { cont.resume(throwing: error) }
    }
}
