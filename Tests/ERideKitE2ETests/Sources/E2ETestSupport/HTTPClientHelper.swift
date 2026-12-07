import Foundation
import Network

/// HTTP response container returned by `HTTPClientHelper`.
public struct HTTPResponseData: Equatable, Sendable {
    public let statusCode: Int
    public let headers: [String: String]
    public let body: Data

    public init(statusCode: Int, headers: [String: String], body: Data) {
        self.statusCode = statusCode
        self.headers = headers
        self.body = body
    }

    public var bodyString: String? {
        String(data: body, encoding: .utf8)
    }

    public func header(_ name: String) -> String? {
        let target = name.lowercased()
        return headers.first(where: { $0.key.lowercased() == target })?.value
    }
}

/// Errors thrown by `HTTPClientHelper`.
public enum HTTPClientHelperError: Error, LocalizedError, Equatable, Sendable {
    case invalidURL(String)
    case nonHTTPResponse
    case tokenNotFound
    case timeout(String)
    case streamEndedBeforeChunk
    case transportError(String)

    public var errorDescription: String? {
        switch self {
        case .invalidURL(let url):
            return "Invalid loopback URL: \(url)"
        case .nonHTTPResponse:
            return "Expected HTTPURLResponse"
        case .tokenNotFound:
            return "RIDE_TOKEN not found in HTML console"
        case .timeout(let detail):
            return "HTTP helper timeout: \(detail)"
        case .streamEndedBeforeChunk:
            return "MJPEG stream ended before delivering a chunk"
        case .transportError(let detail):
            return "HTTP transport error: \(detail)"
        }
    }
}

/// Handle to a live `/stream` MJPEG connection over raw TCP (`NWConnection`) so concurrent tests
/// can inspect `hasActiveStreamClients`, read multipart JPEG frames, and close cleanly.
public final class MJPEGStreamConnection: @unchecked Sendable {
    private let port: UInt16
    private let path: String
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let lock = NSLock()

    private var buffer = Data()
    private var httpHeadersParsed = false
    private var boundary = "erideframe"
    private var readyChunks: [Data] = []
    private var terminalError: Error?
    private var pendingWaits: [(id: UUID, continuation: CheckedContinuation<Data, Error>)] = []
    private var isClosed = false
    private var receiveStarted = false

    fileprivate init(port: UInt16, nwPort: NWEndpoint.Port, path: String) {
        self.port = port
        self.path = path
        self.queue = DispatchQueue(label: "com.eridekit.e2e.mjpeg.\(UUID().uuidString)")
        let conn = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
        self.connection = conn

        conn.stateUpdateHandler = { [weak self] state in
            self?.handleStateChange(state)
        }
        conn.start(queue: queue)
    }

    public func waitForChunk(timeout: TimeInterval = 5.0) async throws -> Data {
        if Task.isCancelled {
            throw CancellationError()
        }

        enum FastResult {
            case chunk(Data)
            case failure(Error)
            case wait
        }
        let fast: FastResult = lock.withLock {
            if !readyChunks.isEmpty {
                return .chunk(readyChunks.removeFirst())
            }
            if let err = terminalError {
                return .failure(err)
            }
            if isClosed {
                return .failure(CancellationError())
            }
            return .wait
        }
        switch fast {
        case .chunk(let data):
            return data
        case .failure(let err):
            throw err
        case .wait:
            break
        }

        let waitID = UUID()
        let timeoutSeconds = max(0.05, timeout)
        let timeoutItem = DispatchWorkItem { [weak self] in
            self?.failWait(id: waitID, error: HTTPClientHelperError.timeout("No complete MJPEG chunk within \(timeout)s"))
        }
        defer { timeoutItem.cancel() }

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    cont.resume(throwing: CancellationError())
                    return
                }
                if !readyChunks.isEmpty {
                    let chunk = readyChunks.removeFirst()
                    lock.unlock()
                    cont.resume(returning: chunk)
                    return
                }
                if let err = terminalError {
                    lock.unlock()
                    cont.resume(throwing: err)
                    return
                }
                if isClosed {
                    lock.unlock()
                    cont.resume(throwing: CancellationError())
                    return
                }
                pendingWaits.append((waitID, cont))
                queue.asyncAfter(deadline: .now() + timeoutSeconds, execute: timeoutItem)
                lock.unlock()
            }
        } onCancel: {
            timeoutItem.cancel()
            failWait(id: waitID, error: CancellationError())
        }
    }

    public func close() {
        let contsToCancel: [CheckedContinuation<Data, Error>] = lock.withLock {
            if isClosed {
                return []
            }
            isClosed = true
            let conts = pendingWaits.map(\.continuation)
            pendingWaits.removeAll()
            return conts
        }
        connection.cancel()
        for cont in contsToCancel {
            cont.resume(throwing: CancellationError())
        }
    }

    deinit {
        close()
    }

    // MARK: - Raw TCP / Multipart Parsing

    private func handleStateChange(_ state: NWConnection.State) {
        switch state {
        case .ready:
            let shouldStart = lock.withLock { () -> Bool in
                if isClosed || receiveStarted {
                    return false
                }
                receiveStarted = true
                return true
            }
            guard shouldStart else { return }

            let request = "GET \(path) HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: keep-alive\r\n\r\n"
            connection.send(content: Data(request.utf8), completion: .contentProcessed { [weak self] error in
                if let error {
                    self?.finishWithFailure(HTTPClientHelperError.transportError(error.localizedDescription))
                }
            })
            receiveLoop()

        case .failed(let error):
            finishWithFailure(HTTPClientHelperError.transportError(error.localizedDescription))

        case .cancelled:
            finishWithFailure(CancellationError())

        default:
            break
        }
    }

    private func receiveLoop() {
        let closed = lock.withLock { isClosed }
        guard !closed else { return }

        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.appendAndProcess(data)
            }
            if let error {
                self.finishWithFailure(HTTPClientHelperError.transportError(error.localizedDescription))
                return
            }
            if isComplete {
                self.handleEOF()
                return
            }
            self.receiveLoop()
        }
    }

    private func appendAndProcess(_ data: Data) {
        var chunksToDeliver: [Data] = []
        var failureToReport: Error?

        lock.lock()
        if !isClosed && terminalError == nil {
            buffer.append(data)
            do {
                if !httpHeadersParsed {
                    try parseHTTPHeadersLocked()
                }
                if httpHeadersParsed {
                    while let part = try extractNextPartLocked() {
                        chunksToDeliver.append(part)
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
            let conts = pendingWaits.map(\.continuation)
            pendingWaits.removeAll()
            lock.unlock()
            connection.cancel()
            for cont in conts {
                cont.resume(throwing: failure)
            }
            return
        }

        var deliveries: [(CheckedContinuation<Data, Error>, Data)] = []
        if !chunksToDeliver.isEmpty {
            while !chunksToDeliver.isEmpty && !pendingWaits.isEmpty {
                let waiter = pendingWaits.removeFirst()
                let chunk = chunksToDeliver.removeFirst()
                deliveries.append((waiter.continuation, chunk))
            }
            if !chunksToDeliver.isEmpty {
                readyChunks.append(contentsOf: chunksToDeliver)
                if readyChunks.count > 16 {
                    readyChunks.removeFirst(readyChunks.count - 16)
                }
            }
        }
        lock.unlock()

        for (contToResume, chunkForCont) in deliveries {
            contToResume.resume(returning: chunkForCont)
        }
    }

    private func handleEOF() {
        let eofError = HTTPClientHelperError.streamEndedBeforeChunk
        let contsToFail: [CheckedContinuation<Data, Error>] = lock.withLock {
            if isClosed || !readyChunks.isEmpty {
                return []
            }
            if terminalError == nil {
                terminalError = eofError
            }
            let conts = pendingWaits.map(\.continuation)
            pendingWaits.removeAll()
            return conts
        }
        for cont in contsToFail {
            cont.resume(throwing: eofError)
        }
    }

    private func failWait(id: UUID, error: Error) {
        let cont: CheckedContinuation<Data, Error>? = lock.withLock {
            guard let index = pendingWaits.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            return pendingWaits.remove(at: index).continuation
        }
        cont?.resume(throwing: error)
    }

    private func finishWithFailure(_ error: Error) {
        let conts: [CheckedContinuation<Data, Error>] = lock.withLock {
            if !isClosed && terminalError == nil {
                terminalError = error
            }
            let list = pendingWaits.map(\.continuation)
            pendingWaits.removeAll()
            return list
        }
        for cont in conts {
            cont.resume(throwing: error)
        }
    }

    private func parseHTTPHeadersLocked() throws {
        let headerSep = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
        guard let headerEnd = buffer.range(of: headerSep) else {
            if buffer.count > 65_536 {
                throw HTTPClientHelperError.nonHTTPResponse
            }
            return
        }

        let headerData = buffer[buffer.startIndex..<headerEnd.lowerBound]
        guard let headerText = String(data: headerData, encoding: .utf8)
            ?? String(data: headerData, encoding: .isoLatin1) else {
            throw HTTPClientHelperError.nonHTTPResponse
        }

        let lines = headerText.components(separatedBy: "\r\n")
        guard let statusLine = lines.first, !statusLine.isEmpty else {
            throw HTTPClientHelperError.nonHTTPResponse
        }

        let statusTokens = statusLine.split(separator: " ", omittingEmptySubsequences: true)
        guard statusTokens.count >= 2, statusTokens[0].uppercased().hasPrefix("HTTP/1.") else {
            throw HTTPClientHelperError.nonHTTPResponse
        }
        guard statusTokens[1] == "200" else {
            throw HTTPClientHelperError.transportError("Unexpected HTTP status for MJPEG stream: \(statusLine)")
        }

        var contentType: String?
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name == "content-type" {
                contentType = value
                break
            }
        }

        guard let ct = contentType, ct.lowercased().contains("multipart/x-mixed-replace") else {
            throw HTTPClientHelperError.transportError(
                "Expected multipart/x-mixed-replace Content-Type, got: \(contentType ?? "missing")"
            )
        }

        if let parsedBoundary = Self.extractBoundary(from: ct) {
            boundary = parsedBoundary
        }

        buffer.removeSubrange(buffer.startIndex..<headerEnd.upperBound)
        httpHeadersParsed = true
    }

    private func extractNextPartLocked() throws -> Data? {
        let marker = Data("--\(boundary)".utf8)
        guard let boundaryRange = buffer.range(of: marker) else {
            return nil
        }

        if boundaryRange.lowerBound > buffer.startIndex {
            buffer.removeSubrange(buffer.startIndex..<boundaryRange.lowerBound)
        }

        let afterBoundary = buffer.index(buffer.startIndex, offsetBy: marker.count)
        guard buffer.distance(from: afterBoundary, to: buffer.endIndex) >= 2 else {
            return nil
        }

        // Closing multipart boundary "--<boundary>--"
        if buffer[afterBoundary] == 0x2D && buffer[buffer.index(after: afterBoundary)] == 0x2D {
            return nil
        }

        let headerSep = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
        guard let partHeaderEnd = buffer.range(of: headerSep, options: [], in: afterBoundary..<buffer.endIndex) else {
            return nil
        }

        let partHeaderData = buffer[buffer.startIndex..<partHeaderEnd.lowerBound]
        guard let partHeaderText = String(data: partHeaderData, encoding: .utf8)
            ?? String(data: partHeaderData, encoding: .isoLatin1) else {
            throw HTTPClientHelperError.transportError("Malformed MJPEG part headers")
        }

        var partContentType: String?
        var contentLength: Int?
        for line in partHeaderText.components(separatedBy: "\r\n").dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if name == "content-type" {
                partContentType = value
            } else if name == "content-length" {
                guard let parsed = Int(value), parsed >= 0 else {
                    throw HTTPClientHelperError.transportError("Invalid Content-Length in MJPEG part: \(value)")
                }
                contentLength = parsed
            }
        }

        if let partContentType, !partContentType.lowercased().contains("image/jpeg") {
            throw HTTPClientHelperError.transportError("Expected image/jpeg MJPEG part, got: \(partContentType)")
        }

        let bodyStart = partHeaderEnd.upperBound
        if let contentLength {
            let available = buffer.distance(from: bodyStart, to: buffer.endIndex)
            guard available >= contentLength else {
                return nil
            }
            let bodyEnd = buffer.index(bodyStart, offsetBy: contentLength)
            let bodySlice = buffer[bodyStart..<bodyEnd]
            guard bodySlice.count >= 4,
                  bodySlice.prefix(2) == Data([0xFF, 0xD8]),
                  bodySlice.suffix(2) == Data([0xFF, 0xD9]) else {
                throw HTTPClientHelperError.transportError("MJPEG part body missing JPEG SOI/EOI markers (FF D8 ... FF D9)")
            }

            var partEnd = bodyEnd
            if buffer.distance(from: bodyEnd, to: buffer.endIndex) >= 2 {
                let b0 = buffer[bodyEnd]
                let b1 = buffer[buffer.index(after: bodyEnd)]
                if b0 == 0x0D && b1 == 0x0A {
                    partEnd = buffer.index(bodyEnd, offsetBy: 2)
                }
            }

            let part = Data(buffer[buffer.startIndex..<partEnd])
            buffer.removeSubrange(buffer.startIndex..<partEnd)
            return part
        }

        // Fallback if Content-Length header is absent: verify JPEG SOI (FF D8) and locate EOI (FF D9)
        guard buffer.distance(from: bodyStart, to: buffer.endIndex) >= 4 else {
            return nil
        }
        guard buffer[bodyStart] == 0xFF && buffer[buffer.index(after: bodyStart)] == 0xD8 else {
            throw HTTPClientHelperError.transportError("MJPEG part body missing JPEG SOI marker (FF D8)")
        }
        let eoiSearchStart = buffer.index(bodyStart, offsetBy: 2)
        guard let eoiRange = buffer.range(of: Data([0xFF, 0xD9]), options: [], in: eoiSearchStart..<buffer.endIndex) else {
            return nil
        }

        var partEnd = eoiRange.upperBound
        if buffer.distance(from: partEnd, to: buffer.endIndex) >= 2 {
            let b0 = buffer[partEnd]
            let b1 = buffer[buffer.index(after: partEnd)]
            if b0 == 0x0D && b1 == 0x0A {
                partEnd = buffer.index(partEnd, offsetBy: 2)
            }
        }

        let part = Data(buffer[buffer.startIndex..<partEnd])
        buffer.removeSubrange(buffer.startIndex..<partEnd)
        return part
    }

    private static func extractBoundary(from contentType: String) -> String? {
        for param in contentType.split(separator: ";").dropFirst() {
            let trimmed = param.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let eqIdx = trimmed.firstIndex(of: "=") else { continue }
            let key = trimmed[..<eqIdx].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard key == "boundary" else { continue }
            var value = String(trimmed[trimmed.index(after: eqIdx)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if value.hasPrefix("\"") && value.hasSuffix("\"") && value.count >= 2 {
                value = String(value.dropFirst().dropLast())
            }
            if !value.isEmpty {
                return value
            }
        }
        return nil
    }
}

/// Async `URLSession` loopback HTTP client helpers for `ERidePreviewServer` opaque-box E2E tests.
public enum HTTPClientHelper {
    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    public static func get(
        port: UInt16,
        path: String,
        headers: [String: String] = [:],
        timeout: TimeInterval = 5.0
    ) async throws -> HTTPResponseData {
        try await request(
            method: "GET",
            port: port,
            path: path,
            headers: headers,
            body: nil,
            timeout: timeout
        )
    }

    public static func post(
        port: UInt16,
        path: String,
        token: String? = nil,
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = 5.0
    ) async throws -> HTTPResponseData {
        var mergedHeaders = headers
        if let token {
            mergedHeaders["X-Ride-Token"] = token
        }
        return try await request(
            method: "POST",
            port: port,
            path: path,
            headers: mergedHeaders,
            body: body,
            timeout: timeout
        )
    }

    public static func request(
        method: String,
        port: UInt16,
        path: String,
        headers: [String: String] = [:],
        body: Data? = nil,
        timeout: TimeInterval = 5.0
    ) async throws -> HTTPResponseData {
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        let urlString = "http://127.0.0.1:\(port)\(normalizedPath)"
        guard let url = URL(string: urlString) else {
            throw HTTPClientHelperError.invalidURL(urlString)
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpMethod = method
        request.httpBody = body
        for (key, value) in headers {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let (data, response) = try await sharedSession.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw HTTPClientHelperError.nonHTTPResponse
        }

        var normalizedHeaders: [String: String] = [:]
        for (key, value) in http.allHeaderFields {
            normalizedHeaders[String(describing: key)] = String(describing: value)
        }
        return HTTPResponseData(statusCode: http.statusCode, headers: normalizedHeaders, body: data)
    }

    /// Extracts `RIDE_TOKEN = "<token>"` from the `HTTPPreviewServer` HTML web console.
    public static func extractSessionToken(fromHTML html: String) -> String? {
        let patterns = [
            #"RIDE_TOKEN\s*=\s*"([^"]+)""#,
            #"RIDE_TOKEN\s*=\s*'([^']+)'"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            let nsRange = NSRange(html.startIndex..<html.endIndex, in: html)
            if let match = regex.firstMatch(in: html, range: nsRange),
               match.numberOfRanges >= 2,
               let range = Range(match.range(at: 1), in: html) {
                let token = String(html[range])
                if !token.isEmpty {
                    return token
                }
            }
        }
        return nil
    }

    /// Opens a live `/stream` MJPEG connection that stays open until `close()` is called.
    public static func openMJPEGStream(port: UInt16, path: String = "/stream") throws -> MJPEGStreamConnection {
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        let urlString = "http://127.0.0.1:\(port)\(normalizedPath)"
        guard port > 0,
              let nwPort = NWEndpoint.Port(rawValue: port),
              URL(string: urlString) != nil else {
            throw HTTPClientHelperError.invalidURL(urlString)
        }
        return MJPEGStreamConnection(port: port, nwPort: nwPort, path: normalizedPath)
    }

    private static func isRetryableMJPEGEarlyError(_ error: Error) -> Bool {
        if case HTTPClientHelperError.streamEndedBeforeChunk = error {
            return true
        }
        if case HTTPClientHelperError.transportError(let detail) = error {
            let lower = detail.lowercased()
            return lower.contains("connection reset")
                || lower.contains("broken pipe")
                || lower.contains("connection abort")
                || lower.contains("econnreset")
                || lower.contains("epipe")
        }
        return false
    }

    /// Reads the first complete MJPEG part from `/stream` (or until `timeout`) and closes the stream cleanly.
    public static func readMJPEGChunk(
        port: UInt16,
        path: String = "/stream",
        timeout: TimeInterval = 5.0
    ) async throws -> Data {
        let maxAttempts = 4
        let deadline = Date().addingTimeInterval(max(0.05, timeout))
        var lastError: Error?

        for attempt in 1...maxAttempts {
            if Task.isCancelled {
                throw CancellationError()
            }
            let remaining = deadline.timeIntervalSinceNow
            if attempt > 1 && remaining <= 0.05 {
                throw lastError ?? HTTPClientHelperError.timeout("No complete MJPEG chunk within \(timeout)s")
            }

            do {
                let connection = try openMJPEGStream(port: port, path: path)
                defer { connection.close() }
                return try await connection.waitForChunk(timeout: max(0.05, remaining))
            } catch {
                if error is CancellationError || Task.isCancelled {
                    throw error
                }
                guard attempt < maxAttempts,
                      isRetryableMJPEGEarlyError(error),
                      deadline.timeIntervalSinceNow > 0.05 else {
                    throw error
                }
                lastError = error
                try await Task.sleep(nanoseconds: 15_000_000)
            }
        }

        throw lastError ?? HTTPClientHelperError.timeout("No complete MJPEG chunk within \(timeout)s")
    }
}
