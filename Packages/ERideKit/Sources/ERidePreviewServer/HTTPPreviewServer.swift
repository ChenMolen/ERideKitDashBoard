import ERideDomain
import Foundation
import Network
import Security

/// Local HTTP preview & remote control server (`Network.framework` `NWListener`, zero external dependencies).
/// Serves an `ERideDash` web console with an auto-embedded 128-bit `sessionToken` and MJPEG `/stream`.
public final class HTTPPreviewServer: @unchecked Sendable {
    public struct StatusPayload: Codable, Equatable, Sendable {
        public var theme: String
        public var themeName: String
        public var demoMode: Bool
        public var speedKmh: Double
        public var rpm: Int
        public var powerWatts: Double
        public var voltage: Double
        public var current: Double
        public var batteryPercent: Double
        public var ecuTempC: Int
        public var motorTempC: Int
        public var source: String
        public var bleStatus: String
        public var streamStatus: String
        public var dashboardConnected: Bool
        public var rttMs: Double?
        public var streamFPS: Double
        public var circumferenceMeters: Double

        public init(
            theme: String,
            themeName: String,
            demoMode: Bool,
            speedKmh: Double,
            rpm: Int,
            powerWatts: Double,
            voltage: Double,
            current: Double,
            batteryPercent: Double,
            ecuTempC: Int,
            motorTempC: Int,
            source: String,
            bleStatus: String,
            streamStatus: String,
            dashboardConnected: Bool,
            rttMs: Double?,
            streamFPS: Double,
            circumferenceMeters: Double
        ) {
            self.theme = theme
            self.themeName = themeName
            self.demoMode = demoMode
            self.speedKmh = speedKmh
            self.rpm = rpm
            self.powerWatts = powerWatts
            self.voltage = voltage
            self.current = current
            self.batteryPercent = batteryPercent
            self.ecuTempC = ecuTempC
            self.motorTempC = motorTempC
            self.source = source
            self.bleStatus = bleStatus
            self.streamStatus = streamStatus
            self.dashboardConnected = dashboardConnected
            self.rttMs = rttMs
            self.streamFPS = streamFPS
            self.circumferenceMeters = circumferenceMeters
        }
    }

    public static let defaultThemes: [ThemeDescriptor] = [
        ThemeDescriptor(id: "navhud", displayName: "战机导航", subtitle: "NAV HUD", shortBadge: "NAV"),
        ThemeDescriptor(id: "cockpit", displayName: "超跑座舱", subtitle: "VIRTUAL COCKPIT", shortBadge: "GT"),
        ThemeDescriptor(id: "kinetik", displayName: "动能竞速", subtitle: "KINETIK RACE", shortBadge: "RACE"),
        ThemeDescriptor(id: "blade", displayName: "锋线竞速", subtitle: "BLADE SPORT", shortBadge: "BLADE"),
        ThemeDescriptor(id: "aurora", displayName: "极光机甲", subtitle: "AURORA MECH", shortBadge: "MECH"),
        ThemeDescriptor(id: "hyper", displayName: "超维引擎", subtitle: "HYPERDRIVE", shortBadge: "WARP"),
        ThemeDescriptor(id: "motopro", displayName: "竞速机车", subtitle: "MOTO PRO", shortBadge: "PRO"),
        ThemeDescriptor(id: "cyber", displayName: "运动霓虹", subtitle: "CYBER NEON", shortBadge: "NEON"),
        ThemeDescriptor(id: "track", displayName: "赛道遥测", subtitle: "TRACK", shortBadge: "GP"),
        ThemeDescriptor(id: "daylight", displayName: "极简高亮", subtitle: "DAYLIGHT", shortBadge: "SUN", isLightAppearance: true),
        ThemeDescriptor(id: "purespeed", displayName: "纯净大字", subtitle: "PURE SPEED", shortBadge: "PURE")
    ]

    private static let maxHeaderBytes = 16_384
    private static let mjpegBoundary = "erideframe"

    private let queue = DispatchQueue(label: "com.eridekit.dashboard.http", qos: .utility)
    private let lock = NSLock()

    private var _statusProvider: (@Sendable () -> StatusPayload)?
    private var _logsProvider: (@Sendable () -> String)?
    private var _onSelectTheme: (@Sendable (String) -> Void)?
    private var _onToggleDemo: (@Sendable (Bool) -> Void)?
    private var _onAction: (@Sendable (String) -> Void)?
    private var _onLog: (@Sendable (String) -> Void)?
    private var _onReadyPort: (@Sendable (UInt16) -> Void)?

    private var _availableThemes: [ThemeDescriptor]
    private var _listener: NWListener?
    private var _latestJPEG: Data = Data()
    private var _boundPort: UInt16 = 0
    private var _sessionToken: String = ""
    private var activeStreamClientCount: Int = 0

    // Mutated exclusively on `self.queue`.
    private var streamClients: [ObjectIdentifier: StreamClient] = [:]

    public var statusProvider: (@Sendable () -> StatusPayload)? {
        get { lock.withLock { _statusProvider } }
        set { lock.withLock { _statusProvider = newValue } }
    }

    public var logsProvider: (@Sendable () -> String)? {
        get { lock.withLock { _logsProvider } }
        set { lock.withLock { _logsProvider = newValue } }
    }

    public var onSelectTheme: (@Sendable (String) -> Void)? {
        get { lock.withLock { _onSelectTheme } }
        set { lock.withLock { _onSelectTheme = newValue } }
    }

    public var onToggleDemo: (@Sendable (Bool) -> Void)? {
        get { lock.withLock { _onToggleDemo } }
        set { lock.withLock { _onToggleDemo = newValue } }
    }

    public var onAction: (@Sendable (String) -> Void)? {
        get { lock.withLock { _onAction } }
        set { lock.withLock { _onAction = newValue } }
    }

    public var onLog: (@Sendable (String) -> Void)? {
        get { lock.withLock { _onLog } }
        set { lock.withLock { _onLog = newValue } }
    }

    public var onReadyPort: (@Sendable (UInt16) -> Void)? {
        get { lock.withLock { _onReadyPort } }
        set { lock.withLock { _onReadyPort = newValue } }
    }

    public var boundPort: UInt16 {
        lock.withLock { _boundPort }
    }

    public var sessionToken: String {
        lock.withLock { _sessionToken }
    }

    public var hasActiveStreamClients: Bool {
        lock.withLock { activeStreamClientCount > 0 }
    }

    public var streamClientCount: Int {
        lock.withLock { activeStreamClientCount }
    }

    private final class StreamClient: @unchecked Sendable {
        let connection: NWConnection
        var inFlight = false

        init(connection: NWConnection) {
            self.connection = connection
        }

        deinit {
            connection.cancel()
        }
    }

    public init(availableThemes: [ThemeDescriptor] = HTTPPreviewServer.defaultThemes) {
        self._availableThemes = availableThemes
    }

    deinit {
        let listenerToCancel = lock.withLock { () -> NWListener? in
            let l = _listener
            _listener = nil
            return l
        }
        listenerToCancel?.cancel()
    }

    public func setAvailableThemes(_ themes: [ThemeDescriptor]) {
        lock.withLock { _availableThemes = themes }
    }

    public func start(port: UInt16) {
        let newToken = Self.generateSessionToken()
        lock.withLock {
            _sessionToken = newToken
            _boundPort = 0
        }

        queue.async { [weak self] in
            guard let self else { return }
            self.stopOnQueue(clearToken: false)
            do {
                let nwPort = NWEndpoint.Port(rawValue: port) ?? .http
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                let listener = try NWListener(using: params, on: nwPort)
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        let actual = listener.port?.rawValue ?? port
                        self.lock.withLock { self._boundPort = actual }
                        let readyCb = self.onReadyPort
                        let logCb = self.onLog
                        DispatchQueue.main.async {
                            readyCb?(actual)
                            logCb?("HTTP 预览控制台已监听端口 \(actual)")
                        }
                    case .failed(let err):
                        let logCb = self.onLog
                        DispatchQueue.main.async {
                            logCb?("HTTP 预览服务失败：\(err.localizedDescription)")
                        }
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { [weak self] conn in
                    self?.handleConnection(conn)
                }
                self.lock.withLock { self._listener = listener }
                listener.start(queue: self.queue)
            } catch {
                let logCb = self.onLog
                DispatchQueue.main.async {
                    logCb?("无法启动 HTTP 预览服务：\(error.localizedDescription)")
                }
            }
        }
    }

    public func stop() {
        queue.async { [weak self] in
            self?.stopOnQueue(clearToken: true)
        }
    }

    private func stopOnQueue(clearToken: Bool) {
        let listenerToCancel = lock.withLock { () -> NWListener? in
            let l = _listener
            _listener = nil
            _boundPort = 0
            if clearToken {
                _sessionToken = ""
            }
            activeStreamClientCount = 0
            return l
        }
        listenerToCancel?.cancel()
        for client in streamClients.values {
            client.connection.cancel()
        }
        streamClients.removeAll()
    }

    private func syncStreamClientCountOnQueue() {
        let count = streamClients.count
        lock.withLock { activeStreamClientCount = count }
    }

    private func removeStreamClientOnQueue(key: ObjectIdentifier) {
        if streamClients.removeValue(forKey: key) != nil {
            syncStreamClientCountOnQueue()
        }
    }

    /// Pushes the latest JPEG frame to all active `/stream` clients with backpressure drop.
    public func updateFrameJPEG(_ jpeg: Data) {
        guard !jpeg.isEmpty else { return }
        lock.withLock { _latestJPEG = jpeg }
        queue.async { [weak self] in
            guard let self, !self.streamClients.isEmpty else { return }
            let header = "--\(Self.mjpegBoundary)\r\nContent-Type: image/jpeg\r\nContent-Length: \(jpeg.count)\r\n\r\n"
            var packet = Data(header.utf8)
            packet.append(jpeg)
            packet.append(contentsOf: [0x0D, 0x0A])

            for (key, client) in self.streamClients {
                guard !client.inFlight else { continue }
                client.inFlight = true
                client.connection.send(content: packet, completion: .contentProcessed { [weak self] error in
                    guard let server = self else { return }
                    server.queue.async {
                        client.inFlight = false
                        if error != nil {
                            client.connection.cancel()
                            server.removeStreamClientOnQueue(key: key)
                        }
                    }
                })
            }
        }
    }

    // MARK: - Connection & HTTP Parsing

    private func handleConnection(_ connection: NWConnection) {
        connection.start(queue: queue)
        receiveHTTPRequest(on: connection, buffer: Data())
    }

    private func receiveHTTPRequest(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            guard error == nil else {
                connection.cancel()
                return
            }
            var accumulated = buffer
            if let data {
                accumulated.append(data)
            }
            if accumulated.count > Self.maxHeaderBytes {
                self.sendSimple(
                    connection,
                    status: "431 Request Header Fields Too Large",
                    contentType: "text/plain",
                    body: Data("Request Header Fields Too Large".utf8)
                )
                return
            }

            if let headerRange = Self.findHeaderEnd(in: accumulated) {
                let headerData = accumulated[..<headerRange.lowerBound]
                guard let requestStr = String(data: headerData, encoding: .utf8) else {
                    self.sendSimple(connection, status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
                    return
                }
                self.route(requestStr, on: connection)
                return
            }

            if isComplete || accumulated.isEmpty {
                if accumulated.isEmpty {
                    connection.cancel()
                } else {
                    self.sendSimple(connection, status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
                }
                return
            }

            self.receiveHTTPRequest(on: connection, buffer: accumulated)
        }
    }

    private static func findHeaderEnd(in data: Data) -> Range<Data.Index>? {
        if let crlfRange = data.range(of: Data([0x0D, 0x0A, 0x0D, 0x0A])) {
            return crlfRange
        }
        return data.range(of: Data([0x0A, 0x0A]))
    }

    private struct ParsedHTTPRequest {
        let method: String
        let path: String
        let queryItems: [URLQueryItem]
        let headers: [String: String]

        func query(_ name: String) -> String? {
            queryItems.first(where: { $0.name == name })?.value
        }
    }

    private static func parseHTTPRequest(_ raw: String) -> ParsedHTTPRequest? {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false)
        guard let firstLine = lines.first, !firstLine.isEmpty else { return nil }

        let parts = firstLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        guard rawTarget.hasPrefix("/"),
              let comps = URLComponents(string: "http://localhost" + rawTarget) else {
            return nil
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard !line.isEmpty else { break }
            if let colon = line.firstIndex(of: ":") {
                let name = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                let value = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                if !name.isEmpty {
                    headers[name] = value
                }
            }
        }

        return ParsedHTTPRequest(
            method: method,
            path: comps.path,
            queryItems: comps.queryItems ?? [],
            headers: headers
        )
    }

    private func route(_ requestStr: String, on conn: NWConnection) {
        guard let req = Self.parseHTTPRequest(requestStr) else {
            sendSimple(conn, status: "400 Bad Request", contentType: "text/plain", body: Data("Bad Request".utf8))
            return
        }

        let isHead = (req.method == "HEAD")
        let effectiveMethod = isHead ? "GET" : req.method

        // Mutation endpoints strictly require POST + valid X-Ride-Token.
        if req.path == "/api/theme" || req.path == "/api/demo" || req.path == "/api/action" {
            guard req.method == "POST" else {
                sendSimple(
                    conn,
                    status: "405 Method Not Allowed",
                    contentType: "application/json",
                    body: Data("{\"ok\":false,\"error\":\"method_not_allowed\"}".utf8),
                    extraHeaders: ["Allow: POST"]
                )
                return
            }

            let expectedToken = sessionToken
            let providedToken = req.headers["x-ride-token"] ?? ""
            guard !expectedToken.isEmpty, Self.constantTimeEquals(providedToken, expectedToken) else {
                sendSimple(
                    conn,
                    status: "403 Forbidden",
                    contentType: "application/json",
                    body: Data("{\"ok\":false,\"error\":\"forbidden\"}".utf8)
                )
                return
            }

            switch req.path {
            case "/api/theme":
                let themes = lock.withLock { _availableThemes }
                if let name = req.query("name"), !name.isEmpty,
                   (themes.isEmpty || themes.contains(where: { $0.id == name })) {
                    let cb = onSelectTheme
                    DispatchQueue.main.async { cb?(name) }
                    sendSimple(conn, status: "200 OK", contentType: "application/json", body: Data("{\"ok\":true}".utf8))
                } else {
                    sendSimple(conn, status: "400 Bad Request", contentType: "application/json", body: Data("{\"ok\":false}".utf8))
                }

            case "/api/demo":
                if let raw = req.query("enabled")?.lowercased(),
                   raw == "1" || raw == "true" || raw == "0" || raw == "false" {
                    let enabled = (raw == "1" || raw == "true")
                    let cb = onToggleDemo
                    DispatchQueue.main.async { cb?(enabled) }
                    sendSimple(conn, status: "200 OK", contentType: "application/json", body: Data("{\"ok\":true}".utf8))
                } else {
                    sendSimple(conn, status: "400 Bad Request", contentType: "application/json", body: Data("{\"ok\":false}".utf8))
                }

            case "/api/action":
                if let action = req.query("name"), !action.isEmpty {
                    let cb = onAction
                    DispatchQueue.main.async { cb?(action) }
                    sendSimple(conn, status: "200 OK", contentType: "application/json", body: Data("{\"ok\":true}".utf8))
                } else {
                    sendSimple(conn, status: "400 Bad Request", contentType: "application/json", body: Data("{\"ok\":false}".utf8))
                }

            default:
                break
            }
            return
        }

        switch (effectiveMethod, req.path) {
        case ("GET", "/"), ("GET", "/index.html"):
            let (token, themes) = lock.withLock { (_sessionToken, _availableThemes) }
            let html = Self.renderHTML(sessionToken: token, themes: themes)
            sendSimple(conn, status: "200 OK", contentType: "text/html; charset=utf-8", body: Data(html.utf8), headOnly: isHead)

        case ("GET", "/stream"):
            let client = StreamClient(connection: conn)
            let key = ObjectIdentifier(client)
            streamClients[key] = client
            syncStreamClientCountOnQueue()

            conn.stateUpdateHandler = { [weak self] state in
                guard let server = self else { return }
                switch state {
                case .failed, .cancelled:
                    server.queue.async {
                        server.removeStreamClientOnQueue(key: key)
                    }
                default:
                    break
                }
            }

            let head = "HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=\(Self.mjpegBoundary)\r\nCache-Control: no-store, no-cache\r\nConnection: close\r\n\r\n"
            conn.send(content: Data(head.utf8), completion: .contentProcessed { [weak self] error in
                guard let self else {
                    conn.cancel()
                    return
                }
                if error != nil {
                    conn.cancel()
                    self.queue.async {
                        self.removeStreamClientOnQueue(key: key)
                    }
                    return
                }
                let current = self.lock.withLock { self._latestJPEG }
                if !current.isEmpty {
                    self.updateFrameJPEG(current)
                }
            })

        case ("GET", "/frame.jpg"):
            let jpeg = lock.withLock { _latestJPEG }
            if jpeg.isEmpty {
                sendSimple(conn, status: "503 Service Unavailable", contentType: "text/plain", body: Data("No frame yet".utf8), headOnly: isHead)
            } else {
                sendSimple(conn, status: "200 OK", contentType: "image/jpeg", body: jpeg, headOnly: isHead)
            }

        case ("GET", "/api/status"):
            if let payload = statusProvider?(), let json = try? JSONEncoder().encode(payload) {
                sendSimple(conn, status: "200 OK", contentType: "application/json; charset=utf-8", body: json, headOnly: isHead)
            } else {
                sendSimple(conn, status: "200 OK", contentType: "application/json", body: Data("{}".utf8), headOnly: isHead)
            }

        case ("GET", "/api/logs"), ("GET", "/logs.txt"):
            let text = logsProvider?() ?? ""
            sendSimple(conn, status: "200 OK", contentType: "text/plain; charset=utf-8", body: Data(text.utf8), headOnly: isHead)

        default:
            sendSimple(conn, status: "404 Not Found", contentType: "text/plain", body: Data("Not Found".utf8), headOnly: isHead)
        }
    }

    private func sendSimple(
        _ conn: NWConnection,
        status: String,
        contentType: String,
        body: Data,
        headOnly: Bool = false,
        extraHeaders: [String] = []
    ) {
        var headerLines = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Cache-Control: no-store",
            "Connection: close"
        ]
        headerLines.append(contentsOf: extraHeaders)
        let headers = headerLines.joined(separator: "\r\n") + "\r\n\r\n"
        var response = Data(headers.utf8)
        if !headOnly {
            response.append(body)
        }
        conn.send(content: response, completion: .contentProcessed { _ in
            conn.cancel()
        })
    }

    // MARK: - Security Helpers

    private static func generateSessionToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status == errSecSuccess {
            return bytes.map { String(format: "%02x", $0) }.joined()
        }
        let hi = UInt64.random(in: UInt64.min...UInt64.max)
        let lo = UInt64.random(in: UInt64.min...UInt64.max)
        return String(format: "%016llx%016llx", hi, lo)
    }

    private static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        guard a.count == b.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<a.count {
            diff |= (a[i] ^ b[i])
        }
        return diff == 0
    }

    private static func escapeHTML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&#39;")
    }

    // MARK: - Embedded Web Console

    private static func renderHTML(sessionToken: String, themes: [ThemeDescriptor]) -> String {
        let safeToken = escapeHTML(sessionToken)
        let themeButtons = themes.map { t in
            let safeID = escapeHTML(t.id)
            let safeName = escapeHTML(t.displayName)
            return "<button class=\"tbtn\" id=\"btn-\(safeID)\" data-theme-id=\"\(safeID)\" onclick=\"setTheme(this.dataset.themeId)\">\(safeName)</button>"
        }.joined(separator: "\n      ")

        return """
        <!DOCTYPE html>
        <html lang="zh-CN">
        <head>
          <meta charset="UTF-8" />
          <meta name="viewport" content="width=device-width, initial-scale=1.0" />
          <title>ERideDash · 实时仪表控制台</title>
          <style>
            :root { --bg:#070b12; --card:#101724; --border:#1f2c42; --fg:#f1f5f9; --muted:#94a3b8; --accent:#0ea5e9; --ok:#22c55e; }
            * { box-sizing: border-box; }
            body { margin:0; padding:18px; background:var(--bg); color:var(--fg); font-family:-apple-system,BlinkMacSystemFont,"PingFang SC",sans-serif; }
            .wrap { max-width: 920px; margin: 0 auto; }
            header { display:flex; justify-content:space-between; align-items:center; flex-wrap:wrap; gap:10px; margin-bottom:14px; }
            h1 { margin:0; font-size:20px; letter-spacing:0.5px; }
            .sub { color:var(--muted); font-size:13px; margin-top:2px; }
            .bezel { background:#020408; border:2px solid #26344a; border-radius:18px; padding:10px; box-shadow:0 16px 40px rgba(0,0,0,.55); }
            .screen { width:100%; aspect-ratio:848/480; background:#000; border-radius:10px; overflow:hidden; display:flex; align-items:center; justify-content:center; }
            .screen img { width:100%; height:100%; object-fit:contain; display:block; }
            .panel { margin-top:14px; background:var(--card); border:1px solid var(--border); border-radius:14px; padding:14px; }
            .grid { display:grid; grid-template-columns:repeat(auto-fit,minmax(130px,1fr)); gap:10px; }
            .stat { background:#0b111c; border:1px solid #1a2538; border-radius:10px; padding:10px 12px; }
            .stat .k { font-size:12px; color:var(--muted); }
            .stat .v { font-size:18px; font-weight:700; margin-top:3px; }
            .themes { display:flex; flex-wrap:wrap; gap:8px; margin-top:10px; }
            button, a.btn { background:#162033; color:var(--fg); border:1px solid #2a3a56; border-radius:9px; padding:8px 13px; font-size:13px; font-weight:600; cursor:pointer; text-decoration:none; display:inline-block; }
            button:hover, a.btn:hover { border-color:var(--accent); }
            button.active { background:var(--accent); color:#04101a; border-color:var(--accent); }
            .actions { display:flex; flex-wrap:wrap; gap:8px; margin-top:12px; }
            pre { background:#060a10; border:1px solid #1b2536; border-radius:10px; padding:10px; max-height:220px; overflow:auto; font-size:12px; color:#cbd5e1; white-space:pre-wrap; }
          </style>
        </head>
        <body>
          <div class="wrap">
            <header>
              <div>
                <h1>ERideDash 实时控制台</h1>
                <div class="sub">电驱遥测实时预览 · 动态仪表投屏</div>
              </div>
              <div id="statusBadge" class="sub">连接中…</div>
            </header>
            <div class="bezel">
              <div class="screen"><img id="liveImg" src="/stream" alt="ERideDash Live" /></div>
            </div>
            <div class="panel">
              <div class="grid">
                <div class="stat"><div class="k">实时车速</div><div class="v" id="sSpeed">-- km/h</div></div>
                <div class="stat"><div class="k">电机转速</div><div class="v" id="sRPM">-- rpm</div></div>
                <div class="stat"><div class="k">输入功率</div><div class="v" id="sPower">-- W</div></div>
                <div class="stat"><div class="k">母线 V / I</div><div class="v" id="sVI">--</div></div>
                <div class="stat"><div class="k">车电估算</div><div class="v" id="sBat">--%</div></div>
                <div class="stat"><div class="k">控温 / 电机</div><div class="v" id="sTemp">--</div></div>
              </div>
              <div class="themes">
                \(themeButtons)
              </div>
              <div class="actions">
                <button id="btnDemo" onclick="toggleDemo()">模拟骑行：关</button>
                <button onclick="sendAction('reset_trip')">归零本次行程</button>
                <a class="btn" href="/frame.jpg" download="eride-dash-frame.jpg">下载当前帧 JPG</a>
                <a class="btn" href="/logs.txt" download="ERideDash-logs.txt">导出日志 .txt</a>
              </div>
            </div>
            <div class="panel">
              <div style="display:flex;justify-content:space-between;align-items:center;margin-bottom:8px;">
                <strong>诊断日志（已脱敏）</strong>
                <button onclick="refreshLogs()">刷新日志</button>
              </div>
              <pre id="logBox">加载中…</pre>
            </div>
          </div>
          <script>
            const RIDE_TOKEN = "\(safeToken)";
            let currentDemo = false;
            async function postWithToken(path) {
              return await fetch(path, {
                method: 'POST',
                headers: { 'X-Ride-Token': RIDE_TOKEN }
              });
            }
            async function setTheme(name) {
              await postWithToken('/api/theme?name=' + encodeURIComponent(name));
              refreshStatus();
            }
            async function toggleDemo() {
              await postWithToken('/api/demo?enabled=' + (currentDemo ? '0' : '1'));
              refreshStatus();
            }
            async function sendAction(name) {
              await postWithToken('/api/action?name=' + encodeURIComponent(name));
              refreshStatus();
            }
            async function refreshStatus() {
              try {
                const res = await fetch('/api/status', { cache: 'no-store' });
                const d = await res.json();
                currentDemo = !!d.demoMode;
                document.getElementById('sSpeed').textContent = (d.speedKmh ?? 0).toFixed(1) + ' km/h';
                document.getElementById('sRPM').textContent = (d.rpm ?? 0) + ' rpm';
                document.getElementById('sPower').textContent = Math.round(d.powerWatts ?? 0) + ' W';
                document.getElementById('sVI').textContent = (d.voltage ?? 0).toFixed(1) + 'V / ' + (d.current ?? 0).toFixed(1) + 'A';
                document.getElementById('sBat').textContent = Math.round(d.batteryPercent ?? 0) + '%';
                document.getElementById('sTemp').textContent = (d.ecuTempC ?? 0) + '°C / ' + (d.motorTempC ?? 0) + '°C';
                document.getElementById('btnDemo').textContent = '模拟骑行：' + (currentDemo ? '开' : '关');
                document.getElementById('btnDemo').classList.toggle('active', currentDemo);
                document.getElementById('statusBadge').textContent = (d.source || '') + ' · ' + (d.bleStatus || '') + ' · ' + (d.streamStatus || '');
                document.querySelectorAll('.tbtn').forEach(b => b.classList.toggle('active', b.dataset.themeId === d.theme));
              } catch (e) {}
            }
            async function refreshLogs() {
              try {
                const res = await fetch('/api/logs', { cache: 'no-store' });
                const text = await res.text();
                const box = document.getElementById('logBox');
                box.textContent = text || '暂无日志';
                box.scrollTop = box.scrollHeight;
              } catch (e) {}
            }
            setInterval(refreshStatus, 1000);
            setInterval(refreshLogs, 4000);
            refreshStatus();
            refreshLogs();
          </script>
        </body>
        </html>
        """
    }
}
