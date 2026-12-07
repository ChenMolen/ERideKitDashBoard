import ERideDomain
import Foundation
import Network
import XCTest
@testable import ERidePreviewServer

final class HTTPPreviewSecurityTests: XCTestCase {
    private final class Box<T>: @unchecked Sendable {
        private let lock = NSLock()
        private var _value: T

        init(_ value: T) {
            self._value = value
        }

        var value: T {
            get { lock.withLock { _value } }
            set { lock.withLock { _value = newValue } }
        }

        @discardableResult
        func modify<R>(_ body: (inout T) -> R) -> R {
            lock.withLock { body(&_value) }
        }
    }

    private func startServerOnLoopback() async throws -> (server: HTTPPreviewServer, port: UInt16) {
        let server = HTTPPreviewServer()
        let boundPortBox = Box<UInt16>(0)
        let readyExp = expectation(description: "HTTPPreviewServer ready")
        server.onReadyPort = { port in
            boundPortBox.value = port
            readyExp.fulfill()
        }
        server.start(port: 0)
        await fulfillment(of: [readyExp], timeout: 5.0)
        let port = boundPortBox.value
        XCTAssertGreaterThan(port, 0)
        return (server, port)
    }

    func testLoopbackStatusFrameLogsHTMLBrandingAndSessionTokenRotation() async throws {
        let (server, port) = try await startServerOnLoopback()
        defer { server.stop() }

        let firstToken = server.sessionToken
        XCTAssertEqual(firstToken.count, 32)
        XCTAssertTrue(firstToken.allSatisfy { ($0 >= "0" && $0 <= "9") || ($0 >= "a" && $0 <= "f") })

        server.statusProvider = {
            HTTPPreviewServer.StatusPayload(
                theme: "cockpit",
                themeName: "超跑座舱",
                demoMode: true,
                speedKmh: 48.5,
                rpm: 641,
                powerWatts: 1520,
                voltage: 53.2,
                current: 28.5,
                batteryPercent: 84,
                ecuTempC: 34,
                motorTempC: 41,
                source: "电控 BLE",
                bleStatus: "已连 CTRL-X1",
                streamStatus: "正在推流",
                dashboardConnected: true,
                rttMs: 22,
                streamFPS: 15,
                circumferenceMeters: 1.26
            )
        }
        server.logsProvider = { "[20:00:00] [BLE] OK" }

        // HTML console auto-embeds sessionToken and uses ERideDash branding.
        let (htmlData, htmlResp) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/")!)
        XCTAssertEqual((htmlResp as? HTTPURLResponse)?.statusCode, 200)
        let html = try XCTUnwrap(String(data: htmlData, encoding: .utf8))
        XCTAssertTrue(html.contains("ERideDash"))
        XCTAssertTrue(html.contains("RIDE_TOKEN = \"\(firstToken)\""))
        XCTAssertTrue(html.contains("X-Ride-Token"))
        XCTAssertFalse(html.lowercased().contains("lingbo"))
        XCTAssertFalse(html.lowercased().contains("ninebot"))
        XCTAssertFalse(html.contains("九号"))

        // Status JSON round-trip.
        let (statusData, statusResp) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/api/status")!)
        XCTAssertEqual((statusResp as? HTTPURLResponse)?.statusCode, 200)
        let decoded = try JSONDecoder().decode(HTTPPreviewServer.StatusPayload.self, from: statusData)
        XCTAssertEqual(decoded.rpm, 641)
        XCTAssertEqual(decoded.speedKmh, 48.5, accuracy: 0.01)

        // Logs endpoint & HEAD request.
        let (logData, logResp) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/logs.txt")!)
        XCTAssertEqual((logResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(String(data: logData, encoding: .utf8), "[20:00:00] [BLE] OK")

        var headReq = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/index.html")!)
        headReq.httpMethod = "HEAD"
        let (headBody, headResp) = try await URLSession.shared.data(for: headReq)
        XCTAssertEqual((headResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertTrue(headBody.isEmpty)

        // Frame endpoint returns 503 before first frame, then 200 JPEG after updateFrameJPEG.
        let (_, preFrameResp) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/frame.jpg")!)
        XCTAssertEqual((preFrameResp as? HTTPURLResponse)?.statusCode, 503)

        server.updateFrameJPEG(Data([0xFF, 0xD8, 0xFF, 0xE0, 0xFF, 0xD9]))
        let (jpgData, jpgResp) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/frame.jpg")!)
        XCTAssertEqual((jpgResp as? HTTPURLResponse)?.statusCode, 200)
        XCTAssertEqual(Array(jpgData.prefix(2)), [0xFF, 0xD8])

        // 404 unknown path.
        let (_, notFoundResp) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/does-not-exist")!)
        XCTAssertEqual((notFoundResp as? HTTPURLResponse)?.statusCode, 404)

        // Restarting rotates sessionToken.
        let restartExp = expectation(description: "HTTPPreviewServer restart")
        server.onReadyPort = { _ in restartExp.fulfill() }
        server.start(port: 0)
        await fulfillment(of: [restartExp], timeout: 5.0)
        let secondToken = server.sessionToken
        XCTAssertEqual(secondToken.count, 32)
        XCTAssertNotEqual(firstToken, secondToken)
    }

    func testMutationSecurityRejectsGETAndMissingOrWrongTokenAndAllowsValidPOST() async throws {
        let (server, port) = try await startServerOnLoopback()
        defer { server.stop() }

        let selectedThemes = Box<[String]>([])
        let demoStates = Box<[Bool]>([])
        let actions = Box<[String]>([])

        server.onSelectTheme = { theme in selectedThemes.modify { $0.append(theme) } }
        server.onToggleDemo = { enabled in demoStates.modify { $0.append(enabled) } }
        server.onAction = { action in actions.modify { $0.append(action) } }

        let token = server.sessionToken
        let mutationTargets = [
            "/api/theme?name=hyper",
            "/api/demo?enabled=1",
            "/api/action?name=reset_trip"
        ]

        // 1. GET mutations (with or without token) are rejected with 405 Method Not Allowed.
        for path in mutationTargets {
            let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)\(path)"))
            let (_, respNoTok) = try await URLSession.shared.data(from: url)
            let httpNoTok = try XCTUnwrap(respNoTok as? HTTPURLResponse)
            XCTAssertEqual(httpNoTok.statusCode, 405)
            XCTAssertEqual(httpNoTok.value(forHTTPHeaderField: "Allow"), "POST")

            var getWithTok = URLRequest(url: url)
            getWithTok.httpMethod = "GET"
            getWithTok.setValue(token, forHTTPHeaderField: "X-Ride-Token")
            let (_, respWithTok) = try await URLSession.shared.data(for: getWithTok)
            XCTAssertEqual((respWithTok as? HTTPURLResponse)?.statusCode, 405)
        }

        // 2. POST with missing or wrong X-Ride-Token returns 403 Forbidden.
        for path in mutationTargets {
            let url = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)\(path)"))

            var missingTok = URLRequest(url: url)
            missingTok.httpMethod = "POST"
            let (_, respMissing) = try await URLSession.shared.data(for: missingTok)
            XCTAssertEqual((respMissing as? HTTPURLResponse)?.statusCode, 403)

            var wrongTok = URLRequest(url: url)
            wrongTok.httpMethod = "POST"
            wrongTok.setValue(String(repeating: "0", count: 32), forHTTPHeaderField: "X-Ride-Token")
            let (_, respWrong) = try await URLSession.shared.data(for: wrongTok)
            XCTAssertEqual((respWrong as? HTTPURLResponse)?.statusCode, 403)
        }

        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(selectedThemes.value.isEmpty)
        XCTAssertTrue(demoStates.value.isEmpty)
        XCTAssertTrue(actions.value.isEmpty)

        // 3. POST with valid token succeeds (case-insensitive header name).
        var reqTheme = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/theme?name=hyper")!)
        reqTheme.httpMethod = "POST"
        reqTheme.setValue(token, forHTTPHeaderField: "x-ride-token")
        let (_, themeResp) = try await URLSession.shared.data(for: reqTheme)
        XCTAssertEqual((themeResp as? HTTPURLResponse)?.statusCode, 200)

        var reqDemo = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/demo?enabled=true")!)
        reqDemo.httpMethod = "POST"
        reqDemo.setValue(token, forHTTPHeaderField: "X-Ride-Token")
        let (_, demoResp) = try await URLSession.shared.data(for: reqDemo)
        XCTAssertEqual((demoResp as? HTTPURLResponse)?.statusCode, 200)

        var reqAction = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/action?name=reset_trip")!)
        reqAction.httpMethod = "POST"
        reqAction.setValue(token, forHTTPHeaderField: "X-Ride-Token")
        let (_, actionResp) = try await URLSession.shared.data(for: reqAction)
        XCTAssertEqual((actionResp as? HTTPURLResponse)?.statusCode, 200)

        try await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(selectedThemes.value, ["hyper"])
        XCTAssertEqual(demoStates.value, [true])
        XCTAssertEqual(actions.value, ["reset_trip"])

        // 4. POST with valid token but invalid params returns 400 Bad Request.
        var badTheme = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/theme?name=unknown_theme")!)
        badTheme.httpMethod = "POST"
        badTheme.setValue(token, forHTTPHeaderField: "X-Ride-Token")
        let (_, badThemeResp) = try await URLSession.shared.data(for: badTheme)
        XCTAssertEqual((badThemeResp as? HTTPURLResponse)?.statusCode, 400)

        var badDemo = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/api/demo?enabled=maybe")!)
        badDemo.httpMethod = "POST"
        badDemo.setValue(token, forHTTPHeaderField: "X-Ride-Token")
        let (_, badDemoResp) = try await URLSession.shared.data(for: badDemo)
        XCTAssertEqual((badDemoResp as? HTTPURLResponse)?.statusCode, 400)
    }

    func testMJPEGStreamConcurrentHasActiveStreamClientsZeroDeadlockAndMalformedTCP() async throws {
        let (server, port) = try await startServerOnLoopback()
        defer { server.stop() }

        XCTAssertFalse(server.hasActiveStreamClients)
        let sampleJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0xFF, 0xD9])
        server.updateFrameJPEG(sampleJPEG)

        // Open a raw NWConnection to /stream and read the MJPEG boundary + JPEG bytes.
        let nwPort = try XCTUnwrap(NWEndpoint.Port(rawValue: port))
        let streamConn = NWConnection(host: "127.0.0.1", port: nwPort, using: .tcp)
        let receivedBox = Box<Data>(Data())
        let streamReadyExp = expectation(description: "MJPEG stream bytes received")
        let fulfilled = Box<Bool>(false)

        let clientQueue = DispatchQueue(label: "test.mjpeg.client")
        @Sendable func readLoop() {
            streamConn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { data, _, _, error in
                if let data {
                    let count = receivedBox.modify { buf -> Int in
                        buf.append(data)
                        return buf.count
                    }
                    if count > 0,
                       let str = String(data: receivedBox.value, encoding: .isoLatin1),
                       str.contains("--erideframe") {
                        if !fulfilled.modify({ let prev = $0; $0 = true; return prev }) {
                            streamReadyExp.fulfill()
                        }
                    }
                }
                if error == nil && !fulfilled.value {
                    readLoop()
                }
            }
        }

        streamConn.stateUpdateHandler = { state in
            if case .ready = state {
                let req = "GET /stream HTTP/1.1\r\nHost: localhost\r\n\r\n"
                streamConn.send(content: Data(req.utf8), completion: .contentProcessed { _ in
                    readLoop()
                })
            }
        }
        streamConn.start(queue: clientQueue)

        await fulfillment(of: [streamReadyExp], timeout: 5.0)
        XCTAssertTrue(server.hasActiveStreamClients)
        XCTAssertGreaterThanOrEqual(server.streamClientCount, 1)

        // Concurrent reads of hasActiveStreamClients alongside updateFrameJPEG must never deadlock.
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<16 {
                group.addTask {
                    for _ in 0..<30 {
                        _ = server.hasActiveStreamClients
                        _ = server.streamClientCount
                        server.updateFrameJPEG(sampleJPEG)
                    }
                }
            }
        }

        streamConn.cancel()

        // Malformed TCP payloads must return 400 or close cleanly without crashing.
        for badPayload in ["GARBAGE\r\n\r\n", "GET relative HTTP/1.1\r\n\r\n"] {
            let badConn = NWConnection(host: "127.0.0.1", port: nwPort, using: .tcp)
            let badExp = expectation(description: "Malformed TCP handled")
            let badDone = Box<Bool>(false)
            badConn.stateUpdateHandler = { state in
                if case .ready = state {
                    badConn.send(content: Data(badPayload.utf8), completion: .contentProcessed { _ in
                        badConn.receive(minimumIncompleteLength: 1, maximumLength: 1024) { data, _, _, _ in
                            if let data, let text = String(data: data, encoding: .utf8) {
                                XCTAssertTrue(text.contains("400 Bad Request"))
                            }
                            if !badDone.modify({ let p = $0; $0 = true; return p }) {
                                badExp.fulfill()
                            }
                            badConn.cancel()
                        }
                    })
                }
            }
            badConn.start(queue: clientQueue)
            await fulfillment(of: [badExp], timeout: 5.0)
        }

        server.stop()
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertFalse(server.hasActiveStreamClients)
    }

    func testCustomThemeDescriptorIDAndNameDoNotInjectJSIntoInlineOnclick() async throws {
        let hostileTheme = ThemeDescriptor(
            id: "x');alert(1);//",
            displayName: "<img src=x onerror=alert(1)>",
            subtitle: "hostile",
            shortBadge: "X"
        )
        let server = HTTPPreviewServer(availableThemes: [hostileTheme])
        let boundPortBox = Box<UInt16>(0)
        let readyExp = expectation(description: "Custom theme HTTPPreviewServer ready")
        server.onReadyPort = { port in
            boundPortBox.value = port
            readyExp.fulfill()
        }
        server.start(port: 0)
        defer { server.stop() }
        await fulfillment(of: [readyExp], timeout: 5.0)
        let port = boundPortBox.value

        let (htmlData, htmlResp) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/")!)
        XCTAssertEqual((htmlResp as? HTTPURLResponse)?.statusCode, 200)
        let html = try XCTUnwrap(String(data: htmlData, encoding: .utf8))

        XCTAssertFalse(html.contains("onclick=\"setTheme('"), "Inline JS string argument in onclick allows entity-decoded XSS")
        XCTAssertTrue(html.contains("data-theme-id=\"x&#39;);alert(1);//\""))
        XCTAssertTrue(html.contains("onclick=\"setTheme(this.dataset.themeId)\""))
        XCTAssertTrue(html.contains("&lt;img src=x onerror=alert(1)&gt;"))
        XCTAssertFalse(html.contains("<img src=x"))
        XCTAssertTrue(html.contains("encodeURIComponent(name)"))
    }
}
