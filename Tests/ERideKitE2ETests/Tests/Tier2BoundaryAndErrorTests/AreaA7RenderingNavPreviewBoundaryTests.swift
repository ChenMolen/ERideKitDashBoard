import CoreGraphics
import CoreVideo
import Foundation
import Network
import XCTest
import ERideDomain
import ERideRendering
import ERideNavigation
import ERidePreviewServer
import E2ETestSupport

final class AreaA7RenderingNavPreviewBoundaryTests: XCTestCase {

    // MARK: - E2E_T2_A7_01 (F26, F27, F28)

    func test_E2E_T2_A7_01_All11ThemesFixedSkeletonNilTelemetryRender() throws {
        XCTAssertEqual(ThemeRegistry.allDescriptors.count, 11)

        let renderer = DashboardRenderer()
        let emptySnapshot = UnifiedRideSnapshot() // all optional telemetry fields nil, navigation nil, weather nil
        let signals = RenderSignals(
            snapshot: emptySnapshot,
            maxSpeedScale: 80,
            maxPowerWatts: 3000.0,
            keepoutDebug: true,
            appearanceMode: .system,
            nowUptime: 42.0
        )

        // All 11 themes render cleanly with nil telemetry across standard (848x480) & compact (480x272)
        for descriptor in ThemeRegistry.allDescriptors {
            for profile in [DashScreenProfiles.standard848x480, DashScreenProfiles.compact480x272] {
                let pb = try XCTUnwrap(
                    renderer.renderPixelBuffer(themeID: descriptor.id, signals: signals, screenProfile: profile),
                    "Failed pixelBuffer render for theme \(descriptor.id) on \(profile.id)"
                )
                XCTAssertEqual(CVPixelBufferGetWidth(pb), profile.width)
                XCTAssertEqual(CVPixelBufferGetHeight(pb), profile.height)
            }
        }

        // Wide & UltraWide profiles also render cleanly with nil telemetry, and scale metrics clamp thin strokes >= 1.4px
        for profile in DashScreenProfiles.allPresets {
            let metrics = DashScaleMetrics(screenProfile: profile)
            XCTAssertGreaterThanOrEqual(metrics.outputStrokeWidth(forReferenceWidth: 0.1), DashScaleMetrics.minOutputStrokeWidth - 1e-6)
            let cg = try XCTUnwrap(renderer.renderCGImage(themeID: "cockpit", signals: signals, screenProfile: profile))
            XCTAssertEqual(cg.width, profile.width)
            XCTAssertEqual(cg.height, profile.height)
        }

        // Case-insensitive canonicalization & unknown theme fallback resolve deterministically and encode valid JPEG/PNG bytes
        XCTAssertEqual(ThemeRegistry.canonicalID("  MotoPro  "), "motopro")
        XCTAssertEqual(ThemeRegistry.resolvedDescriptor(forID: "nonexistent_theme").id, ThemeRegistry.defaultThemeID)
        let fallbackCG = try XCTUnwrap(renderer.renderCGImage(themeID: "nonexistent_theme", signals: signals))
        let jpeg = try XCTUnwrap(DashboardRenderer.encodeJPEG(fallbackCG))
        let png = try XCTUnwrap(DashboardRenderer.encodePNG(fallbackCG))
        XCTAssertGreaterThan(jpeg.count, 500)
        XCTAssertGreaterThan(png.count, 500)
        XCTAssertEqual(Array(jpeg.prefix(2)), [0xFF, 0xD8])
        XCTAssertEqual(Array(jpeg.suffix(2)), [0xFF, 0xD9])
    }

    // MARK: - E2E_T2_A7_02 (F30)

    func test_E2E_T2_A7_02_HTTPPreviewServerRejectsGETMutationsAndBadTokens403() async throws {
        let server = HTTPPreviewServer()
        let selectedThemes = LockedBox<[String]>([])
        let toggledDemos = LockedBox<[Bool]>([])
        let actions = LockedBox<[String]>([])

        server.onSelectTheme = { theme in selectedThemes.withValue { $0.append(theme) } }
        server.onToggleDemo = { enabled in toggledDemos.withValue { $0.append(enabled) } }
        server.onAction = { act in actions.withValue { $0.append(act) } }

        server.start(port: 0)
        defer { server.stop() }

        let ready = await AsyncPoller.waitUntil(timeout: 3.0) { server.boundPort > 0 }
        XCTAssertTrue(ready)
        let port = server.boundPort

        // 1. GET / returns HTML with embedded 32-hex RIDE_TOKEN matching server.sessionToken
        let home = try await HTTPClientHelper.get(port: port, path: "/")
        XCTAssertEqual(home.statusCode, 200)
        let html = try XCTUnwrap(home.bodyString)
        let token = try XCTUnwrap(HTTPClientHelper.extractSessionToken(fromHTML: html))
        XCTAssertEqual(token, server.sessionToken)
        XCTAssertEqual(token.count, 32)

        // 2. GET mutations on /api/theme, /api/demo, /api/action MUST be rejected with 405 Method Not Allowed
        for getPath in ["/api/theme?name=cyber", "/api/demo?enabled=1", "/api/action?name=reset_trip"] {
            let res = try await HTTPClientHelper.get(port: port, path: getPath)
            XCTAssertEqual(res.statusCode, 405, "Expected 405 for GET \(getPath)")
            XCTAssertEqual(res.header("Allow"), "POST")
        }

        // 3. POST without token or with wrong token (including same-length wrong token) MUST return 403 Forbidden
        let wrongSameLengthToken = String(repeating: token.first == "a" ? "b" : "a", count: token.count)
        for postPath in ["/api/theme?name=cyber", "/api/demo?enabled=1", "/api/action?name=reset_trip"] {
            let missingTok = try await HTTPClientHelper.post(port: port, path: postPath, token: nil)
            XCTAssertEqual(missingTok.statusCode, 403, "Expected 403 for missing token on \(postPath)")

            let badTok = try await HTTPClientHelper.post(port: port, path: postPath, token: wrongSameLengthToken)
            XCTAssertEqual(badTok.statusCode, 403, "Expected 403 for bad token on \(postPath)")
        }

        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(selectedThemes.get().isEmpty)
        XCTAssertTrue(toggledDemos.get().isEmpty)
        XCTAssertTrue(actions.get().isEmpty)

        // 4. Unknown theme with valid token returns 400 Bad Request; valid theme returns 200 OK
        let badTheme = try await HTTPClientHelper.post(port: port, path: "/api/theme?name=unknown_theme", token: token)
        XCTAssertEqual(badTheme.statusCode, 400)

        let goodTheme = try await HTTPClientHelper.post(port: port, path: "/api/theme?name=cyber", token: token)
        XCTAssertEqual(goodTheme.statusCode, 200)
        let callbackFired = await AsyncPoller.waitUntil(timeout: 2.0) { selectedThemes.get() == ["cyber"] }
        XCTAssertTrue(callbackFired)
    }

    // MARK: - E2E_T2_A7_03 (F30)

    func test_E2E_T2_A7_03_HTTPPreviewServerHasActiveStreamClientsConcurrentNoDeadlock() async throws {
        let server = HTTPPreviewServer()
        // Intentionally query `server.hasActiveStreamClients` and `server.streamClientCount` from inside callbacks
        // to verify zero lock-reentrancy or `queue.sync` deadlock under concurrent load.
        server.statusProvider = { [weak server] in
            let active = server?.hasActiveStreamClients ?? false
            let count = server?.streamClientCount ?? 0
            return HTTPPreviewServer.StatusPayload(
                theme: "cockpit",
                themeName: "超跑座舱",
                demoMode: false,
                speedKmh: 28.0,
                rpm: 400,
                powerWatts: 750.0,
                voltage: 52.0,
                current: 14.4,
                batteryPercent: 84.0,
                ecuTempC: 30,
                motorTempC: 38,
                source: "Lingbo",
                bleStatus: "Connected",
                streamStatus: active ? "Streaming(\(count))" : "Idle",
                dashboardConnected: active,
                rttMs: 8.5,
                streamFPS: 30.0,
                circumferenceMeters: 1.36
            )
        }
        server.logsProvider = { [weak server] in
            "streamActive=\(server?.hasActiveStreamClients ?? false) clients=\(server?.streamClientCount ?? 0)"
        }

        server.start(port: 0)
        defer { server.stop() }
        let ready = await AsyncPoller.waitUntil(timeout: 3.0) { server.boundPort > 0 }
        XCTAssertTrue(ready)
        let port = server.boundPort
        XCTAssertFalse(server.hasActiveStreamClients)
        XCTAssertEqual(server.streamClientCount, 0)

        // Render a valid JPEG frame
        let renderer = DashboardRenderer()
        let cg = try XCTUnwrap(renderer.renderCGImage(
            themeID: "cockpit",
            signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 28.0))
        ))
        let jpeg = try XCTUnwrap(DashboardRenderer.encodeJPEG(cg))
        server.updateFrameJPEG(jpeg)

        // Open 2 concurrent raw TCP MJPEG /stream connections
        let stream1 = try RawMJPEGStreamClient(port: port)
        let stream2 = try RawMJPEGStreamClient(port: port)
        defer {
            stream1.close()
            stream2.close()
        }

        let twoClientsActive = await AsyncPoller.waitUntil(timeout: 3.0) {
            server.hasActiveStreamClients && server.streamClientCount == 2
        }
        XCTAssertTrue(twoClientsActive)

        // Push frames and verify both streams receive valid multipart MJPEG boundaries and JPEG payload
        server.updateFrameJPEG(jpeg)
        let received1 = await AsyncPoller.waitUntil(timeout: 3.0) {
            stream1.receivedData.count > jpeg.count
        }
        let received2 = await AsyncPoller.waitUntil(timeout: 3.0) {
            stream2.receivedData.count > jpeg.count
        }
        XCTAssertTrue(received1)
        XCTAssertTrue(received2)
        let text1 = String(decoding: stream1.receivedData, as: UTF8.self)
        XCTAssertTrue(text1.contains("multipart/x-mixed-replace; boundary=erideframe"))
        XCTAssertTrue(text1.contains("--erideframe\r\nContent-Type: image/jpeg"))

        // Hammer status, logs, frame.jpg, updateFrameJPEG, and hasActiveStreamClients concurrently
        try await withThrowingTaskGroup(of: Void.self) { group in
            for idx in 0..<20 {
                group.addTask {
                    if idx % 4 == 0 {
                        server.updateFrameJPEG(jpeg)
                        _ = server.hasActiveStreamClients
                        _ = server.streamClientCount
                    } else if idx % 4 == 1 {
                        let statusRes = try await HTTPClientHelper.get(port: port, path: "/api/status", timeout: 3.0)
                        XCTAssertEqual(statusRes.statusCode, 200)
                    } else if idx % 4 == 2 {
                        let logRes = try await HTTPClientHelper.get(port: port, path: "/api/logs", timeout: 3.0)
                        XCTAssertEqual(logRes.statusCode, 200)
                    } else {
                        let frameRes = try await HTTPClientHelper.get(port: port, path: "/frame.jpg", timeout: 3.0)
                        XCTAssertEqual(frameRes.statusCode, 200)
                    }
                }
            }
            try await group.waitForAll()
        }

        stream1.close()
        stream2.close()
        let zeroClients = await AsyncPoller.waitUntil(timeout: 3.0) {
            server.updateFrameJPEG(jpeg)
            return !server.hasActiveStreamClients && server.streamClientCount == 0
        }
        XCTAssertTrue(zeroClients)
    }

    // MARK: - E2E_T2_A7_04 (F28)

    func test_E2E_T2_A7_04_DashboardFrameGateBoundaryFPS0And240() {
        var gate = DashboardFrameGate()

        // 1. Non-finite uptime rejected safely
        XCTAssertFalse(gate.shouldRenderFrame(
            at: .nan,
            targetFPS: 30,
            idleGateEnabled: false,
            speedKmh: 20.0,
            powerWatts: 500.0,
            themeHasAmbientAnimation: false
        ))

        // 2. targetFPS = 0 clamps to minFPS = 1 (interval 1.0s * 0.92 = 0.92s)
        XCTAssertTrue(gate.shouldRenderFrame(
            at: 10.0,
            targetFPS: 0,
            idleGateEnabled: false,
            speedKmh: 20.0,
            powerWatts: 500.0,
            themeHasAmbientAnimation: false
        ))
        XCTAssertFalse(gate.shouldRenderFrame(
            at: 10.5,
            targetFPS: 0,
            idleGateEnabled: false,
            speedKmh: 20.0,
            powerWatts: 500.0,
            themeHasAmbientAnimation: false
        ))
        XCTAssertTrue(gate.shouldRenderFrame(
            at: 11.0,
            targetFPS: 0,
            idleGateEnabled: false,
            speedKmh: 20.0,
            powerWatts: 500.0,
            themeHasAmbientAnimation: false
        ))

        // 3. targetFPS = 240 clamps to maxFPS = 120 (interval 1/120s ≈ 8.33ms, 0.92 * interval ≈ 7.67ms)
        gate.reset()
        XCTAssertTrue(gate.shouldRenderFrame(
            at: 20.0,
            targetFPS: 240,
            idleGateEnabled: false,
            speedKmh: 35.0,
            powerWatts: 900.0,
            themeHasAmbientAnimation: false
        ))
        // 4ms < 7.67ms -> throttled by 120 FPS ceiling (not 240 FPS!)
        XCTAssertFalse(gate.shouldRenderFrame(
            at: 20.004,
            targetFPS: 240,
            idleGateEnabled: false,
            speedKmh: 35.0,
            powerWatts: 900.0,
            themeHasAmbientAnimation: false
        ))
        // 9ms >= 7.67ms -> allowed
        XCTAssertTrue(gate.shouldRenderFrame(
            at: 20.009,
            targetFPS: 240,
            idleGateEnabled: false,
            speedKmh: 35.0,
            powerWatts: 900.0,
            themeHasAmbientAnimation: false
        ))

        // 4. Idle gate at standstill throttles to 3 FPS static / 6 FPS ambient, woken by wakeImmediately for 2.0s
        gate.reset()
        XCTAssertTrue(gate.shouldRenderFrame(
            at: 30.0,
            targetFPS: 60,
            idleGateEnabled: true,
            speedKmh: 0.2,
            powerWatts: 20.0,
            themeHasAmbientAnimation: false
        ))
        // 0.20s < 0.306s (3 FPS) -> throttled
        XCTAssertFalse(gate.shouldRenderFrame(
            at: 30.20,
            targetFPS: 60,
            idleGateEnabled: true,
            speedKmh: 0.2,
            powerWatts: 20.0,
            themeHasAmbientAnimation: false
        ))
        // Ambient animation enables 6 FPS (interval ~0.166s * 0.92 = 0.153s)
        XCTAssertTrue(gate.shouldRenderFrame(
            at: 30.20,
            targetFPS: 60,
            idleGateEnabled: true,
            speedKmh: 0.2,
            powerWatts: 20.0,
            themeHasAmbientAnimation: true
        ))

        gate.wakeImmediately(at: 40.0)
        XCTAssertTrue(gate.shouldRenderFrame(
            at: 40.02,
            targetFPS: 60,
            idleGateEnabled: true,
            speedKmh: 0.0,
            powerWatts: 0.0,
            themeHasAmbientAnimation: false
        ))
    }

    // MARK: - E2E_T2_A7_05 (F29)

    func test_E2E_T2_A7_05_AmapNavigationAndWeatherMalformedJSON() async throws {
        // 1. Malformed / error / incomplete Amap JSON responses
        XCTAssertThrowsError(try AmapWebServiceClient.parseInputTipsJSON(Data("not json".utf8), originWGS84: nil))
        XCTAssertThrowsError(try AmapWebServiceClient.parseInputTipsJSON(Data("[]".utf8), originWGS84: nil)) { err in
            XCTAssertEqual(err as? AmapWebServiceClient.AmapError, .decodeFailed)
        }

        let error10009JSON = Data("{\"status\":\"0\",\"info\":\"USERKEY_PLAT_NOMATCH\",\"infocode\":\"10009\"}".utf8)
        XCTAssertThrowsError(try AmapWebServiceClient.parseInputTipsJSON(error10009JSON, originWGS84: nil)) { err in
            XCTAssertEqual(err as? AmapWebServiceClient.AmapError, .apiError(info: "USERKEY_PLAT_NOMATCH", infocode: "10009"))
            XCTAssertTrue((err as? AmapWebServiceClient.AmapError)?.errorDescription?.contains("10009") == true)
        }

        // Partial corrupt tips array skips bad rows without failing valid rows
        let mixedTipsJSON = Data("""
        {
          "status": "1",
          "tips": [
            { "name": "", "location": "121.47,31.23" },
            { "name": "BadLoc", "location": "nan,inf" },
            { "name": "MissingLoc" },
            { "id": "poi-1", "name": "Century Park", "location": "121.553,31.215", "address": "Pudong" }
          ]
        }
        """.utf8)
        let parsedTips = try AmapWebServiceClient.parseInputTipsJSON(
            mixedTipsJSON,
            originWGS84: NavigationGeoPoint(latitude: 31.23, longitude: 121.47)
        )
        XCTAssertEqual(parsedTips.count, 1)
        XCTAssertEqual(parsedTips.first?.id, "poi-1")

        // Empty route / missing steps throws .noRouteFound
        let dest = NavigationPOI(id: "d1", name: "Dest", address: "Addr", location: NavigationGeoPoint(latitude: 31.22, longitude: 121.55))
        let noPathsJSON = Data("{\"status\":\"1\",\"route\":{\"paths\":[]}}".utf8)
        XCTAssertThrowsError(try AmapWebServiceClient.parseRouteV5JSON(noPathsJSON, destination: dest, mode: .ebike)) { err in
            XCTAssertEqual(err as? AmapWebServiceClient.AmapError, .noRouteFound)
        }

        // Missing API key throws .missingKey; corrupt dark map tile returns nil safely
        let client = AmapWebServiceClient(
            transport: { _ in throw URLError(.badServerResponse) },
            secretStore: E2EFaultSecretStore()
        )
        XCTAssertNil(client.processDarkMapTile(Data([0x00, 0xFF, 0x11])))
        do {
            _ = try await client.searchPOI(query: "Park", around: nil)
            XCTFail("Expected AmapError.missingKey")
        } catch let err as AmapWebServiceClient.AmapError {
            XCTAssertEqual(err, .missingKey)
        }

        // 2. AmapWeather malformed JSON, out-of-range temperature, and non-crashing refresh failure
        XCTAssertEqual(AmapWeather.parseRegeoAdcode(Data("corrupt".utf8)), "")
        XCTAssertEqual(AmapWeather.parseRegeoAdcode(Data("{\"status\":\"1\",\"regeocode\":{\"addressComponent\":{\"adcode\":\"12345\"}}}".utf8)), "")
        XCTAssertEqual(AmapWeather.parseRegeoAdcode(Data("{\"status\":\"1\",\"regeocode\":{\"addressComponent\":{\"adcode\":\"310115\"}}}".utf8)), "310115")

        XCTAssertNil(AmapWeather.parseLive(Data("corrupt".utf8)))
        XCTAssertNil(AmapWeather.parseLive(Data("{\"status\":\"1\",\"lives\":[{\"weather\":\"\"}]}".utf8)))
        let outOfRangeTemp = try XCTUnwrap(AmapWeather.parseLive(Data("{\"status\":\"1\",\"lives\":[{\"weather\":\"晴\",\"temperature\":\"999\"}]}".utf8)))
        XCTAssertEqual(outOfRangeTemp.weather, "晴")
        XCTAssertNil(outOfRangeTemp.temperatureC)
        XCTAssertNil(AmapWeather.parseTodayCast(Data("{\"status\":\"1\",\"forecasts\":[]}".utf8)))

        let weatherSvc = AmapWeatherService(fetch: { _, _ in Data("bad_json".utf8) })
        let point = NavigationGeoPoint(latitude: 31.23, longitude: 121.47)
        weatherSvc.markAttempt(key: "test_key_123", uptimeSec: 10.0)
        await weatherSvc.refresh(key: "test_key_123", gcj02: point)
        XCTAssertFalse(weatherSvc.current.hasData)
        XCTAssertFalse(weatherSvc.needsRefresh(key: "test_key_123", gcj02: point, uptimeSec: 50.0))
        XCTAssertTrue(weatherSvc.needsRefresh(key: "test_key_123", gcj02: point, uptimeSec: 135.0))
    }
}

private final class RawMJPEGStreamClient: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "com.eridekit.e2e.rawmjpeg")
    private let lock = NSLock()
    private var buffer = Data()

    var receivedData: Data {
        lock.withLock { buffer }
    }

    init(port: UInt16) throws {
        guard let nwPort = NWEndpoint.Port(rawValue: port) else {
            throw URLError(.badURL)
        }
        let conn = NWConnection(host: .ipv4(.loopback), port: nwPort, using: .tcp)
        self.connection = conn
        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            if case .ready = state {
                let req = Data("GET /stream HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: close\r\n\r\n".utf8)
                conn.send(content: req, completion: .contentProcessed { _ in })
                self.receiveLoop()
            }
        }
        conn.start(queue: queue)
    }

    private func receiveLoop() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.lock.withLock { self.buffer.append(data) }
            }
            if error == nil && !isComplete {
                self.receiveLoop()
            }
        }
    }

    func close() {
        connection.cancel()
    }
}
