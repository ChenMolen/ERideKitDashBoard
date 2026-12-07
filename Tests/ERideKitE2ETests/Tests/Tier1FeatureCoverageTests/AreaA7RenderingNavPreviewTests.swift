import CoreGraphics
import CoreVideo
import Foundation
import Network
import XCTest
import ERideDomain
import ERideCore
import ERideRendering
import ERideNavigation
import ERidePreviewServer
import E2ETestSupport

final class AreaA7RenderingNavPreviewTests: XCTestCase {

    // MARK: - E2E_T1_A7_01 (F26)

    func test_E2E_T1_A7_01_DashScreenProfilesAndReactiveLayoutMetrics() {
        let presets = DashScreenProfiles.allPresets
        XCTAssertEqual(presets.count, 4)
        XCTAssertEqual(DashScreenProfiles.preset(forID: "SCREEN.480X272"), DashScreenProfiles.compact480x272)
        XCTAssertEqual(DashScreenProfiles.preset(forID: "screen.848x480"), DashScreenProfiles.standard848x480)
        XCTAssertEqual(DashScreenProfiles.preset(forID: "screen.1024x600"), DashScreenProfiles.wide1024x600)
        XCTAssertEqual(DashScreenProfiles.preset(forID: "screen.1024x480"), DashScreenProfiles.ultraWide1024x480)

        let standardMetrics = DashScaleMetrics(screenProfile: .standard848x480)
        XCTAssertEqual(standardMetrics.uniformScale, 1.0, accuracy: 0.0001)
        XCTAssertEqual(standardMetrics.offsetX, 0.0, accuracy: 0.0001)
        XCTAssertEqual(standardMetrics.offsetY, 0.0, accuracy: 0.0001)

        // Compact 480x272 scales down uniformly (~0.566) -> minReferenceStrokeWidth enforces >= 1.4 output px
        let compactMetrics = DashScaleMetrics(screenProfile: DashScreenProfiles.compact480x272)
        XCTAssertEqual(compactMetrics.uniformScale, 480.0 / 848.0, accuracy: 0.001)
        XCTAssertGreaterThan(compactMetrics.offsetY, 0.0)
        XCTAssertGreaterThanOrEqual(
            compactMetrics.outputStrokeWidth(forReferenceWidth: 0.5),
            DashScaleMetrics.minOutputStrokeWidth - 0.001
        )

        // Ultra-wide 1024x480 centers horizontally (offsetX > 0)
        let ultraMetrics = DashScaleMetrics(screenProfile: DashScreenProfiles.ultraWide1024x480)
        XCTAssertEqual(ultraMetrics.uniformScale, 1.0, accuracy: 0.001)
        XCTAssertEqual(ultraMetrics.offsetX, (1024.0 - 848.0) * 0.5, accuracy: 0.001)

        let signals = RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 40.0), maxSpeedScale: 80)
        var fx = RenderPowerFX()
        fx.displayedSpeed = 40.0
        let rc = DashRenderContext(screenProfile: DashScreenProfiles.compact480x272, signals: signals, fx: fx)
        XCTAssertEqual(rc.speedFraction, 0.5, accuracy: 0.001)
        XCTAssertGreaterThanOrEqual(rc.strokeWidth(0.5) * rc.scaleMetrics.uniformScale, DashScaleMetrics.minOutputStrokeWidth - 0.001)
        XCTAssertEqual(DashRenderContext.topBarKeepout.height, 46.0)
        XCTAssertEqual(DashRenderContext.rightCardKeepout.minX, 616.0)
    }

    // MARK: - E2E_T1_A7_02 (F27)

    func test_E2E_T1_A7_02_DashboardRendererDynamicPixelBufferPoolAndThemeRegistry() throws {
        XCTAssertEqual(ThemeRegistry.allDescriptors.count, 11)
        XCTAssertEqual(ThemeRegistry.defaultThemeID, "cockpit")
        XCTAssertEqual(ThemeRegistry.canonicalID("  MOTOPro  "), "motopro")
        XCTAssertEqual(ThemeRegistry.resolvedDescriptor(forID: "unknown_theme").id, "cockpit")
        XCTAssertNotNil(ThemeRegistry.descriptor(forID: "motopro"))

        let cockpitOverlay = ThemeRegistry.overlayPlacement(forID: "cockpit")
        XCTAssertEqual(cockpitOverlay.nav, .embedded)
        XCTAssertEqual(cockpitOverlay.tpms, .embedded)

        let purespeedOverlay = ThemeRegistry.overlayPlacement(forID: "purespeed")
        XCTAssertEqual(purespeedOverlay.nav, .embedded)
        XCTAssertEqual(purespeedOverlay.tpms, .adaptiveLeft)

        let renderer = DashboardRenderer()
        let snapshot = UnifiedRideSnapshot(
            uptime: 10.0,
            speedKmh: 42.0,
            powerWatts: 1200.0,
            batteryPercent: 80.0,
            batteryVoltageVolts: 72.5
        )
        let signals = RenderSignals(snapshot: snapshot, maxSpeedScale: 80, maxPowerWatts: 3000, nowUptime: 10.0)

        // Render across different screen sizes to exercise dynamic CVPixelBufferPool rebuild
        let pb848 = try XCTUnwrap(renderer.renderPixelBuffer(themeID: "cockpit", signals: signals, screenProfile: DashScreenProfiles.standard848x480))
        XCTAssertEqual(CVPixelBufferGetWidth(pb848), 848)
        XCTAssertEqual(CVPixelBufferGetHeight(pb848), 480)

        let pb480 = try XCTUnwrap(renderer.renderPixelBuffer(themeID: "navhud", signals: signals, screenProfile: DashScreenProfiles.compact480x272))
        XCTAssertEqual(CVPixelBufferGetWidth(pb480), 480)
        XCTAssertEqual(CVPixelBufferGetHeight(pb480), 272)

        let pb1024 = try XCTUnwrap(renderer.renderPixelBuffer(themeID: "motopro", signals: signals, screenProfile: DashScreenProfiles.wide1024x600))
        XCTAssertEqual(CVPixelBufferGetWidth(pb1024), 1024)
        XCTAssertEqual(CVPixelBufferGetHeight(pb1024), 600)

        let frame = try XCTUnwrap(renderer.renderFrame(themeID: "cockpit", signals: signals, screenProfile: DashScreenProfiles.standard848x480))
        XCTAssertEqual(frame.width, 848)
        XCTAssertEqual(frame.height, 480)
        XCTAssertNotNil(DashboardRenderer.pixelBuffer(from: frame))

        let cgImage = try XCTUnwrap(renderer.renderCGImage(themeID: "cockpit", signals: signals, screenProfile: DashScreenProfiles.standard848x480))
        let jpegData = try XCTUnwrap(DashboardRenderer.encodeJPEG(cgImage, quality: 0.8))
        let pngData = try XCTUnwrap(DashboardRenderer.encodePNG(cgImage))
        XCTAssertGreaterThan(jpegData.count, 1000)
        XCTAssertGreaterThan(pngData.count, 1000)
    }

    // MARK: - E2E_T1_A7_03 (F28)

    func test_E2E_T1_A7_03_DashboardFrameGate120FPSAndIdleDrain() {
        var gate = DashboardFrameGate()

        // Active riding at 120 FPS (8.33 ms interval)
        XCTAssertTrue(gate.shouldRenderFrame(at: 10.000, targetFPS: 120, idleGateEnabled: true, speedKmh: 25.0, powerWatts: 600.0, themeHasAmbientAnimation: false))
        // Too soon (4ms later) -> blocked
        XCTAssertFalse(gate.shouldRenderFrame(at: 10.004, targetFPS: 120, idleGateEnabled: true, speedKmh: 25.0, powerWatts: 600.0, themeHasAmbientAnimation: false))
        // At 8.4ms -> allowed
        XCTAssertTrue(gate.shouldRenderFrame(at: 10.0084, targetFPS: 120, idleGateEnabled: true, speedKmh: 25.0, powerWatts: 600.0, themeHasAmbientAnimation: false))

        // Stationary idle drain: outside wake window, static theme throttled to 3 FPS (0.333s)
        gate.reset()
        XCTAssertTrue(gate.shouldRenderFrame(at: 20.00, targetFPS: 60, idleGateEnabled: true, speedKmh: 0.0, powerWatts: 0.0, themeHasAmbientAnimation: false))
        XCTAssertFalse(gate.shouldRenderFrame(at: 20.20, targetFPS: 60, idleGateEnabled: true, speedKmh: 0.0, powerWatts: 0.0, themeHasAmbientAnimation: false))
        XCTAssertTrue(gate.shouldRenderFrame(at: 20.34, targetFPS: 60, idleGateEnabled: true, speedKmh: 0.0, powerWatts: 0.0, themeHasAmbientAnimation: false))

        // Stationary ambient theme throttled to 6 FPS (0.166s)
        gate.reset()
        XCTAssertTrue(gate.shouldRenderFrame(at: 30.00, targetFPS: 60, idleGateEnabled: true, speedKmh: 0.0, powerWatts: 0.0, themeHasAmbientAnimation: true))
        XCTAssertFalse(gate.shouldRenderFrame(at: 30.10, targetFPS: 60, idleGateEnabled: true, speedKmh: 0.0, powerWatts: 0.0, themeHasAmbientAnimation: true))
        XCTAssertTrue(gate.shouldRenderFrame(at: 30.17, targetFPS: 60, idleGateEnabled: true, speedKmh: 0.0, powerWatts: 0.0, themeHasAmbientAnimation: true))

        // wakeImmediately grants 2.0s full-FPS window even while stationary
        gate.wakeImmediately(at: 40.0)
        XCTAssertTrue(gate.shouldRenderFrame(at: 40.02, targetFPS: 60, idleGateEnabled: true, speedKmh: 0.0, powerWatts: 0.0, themeHasAmbientAnimation: false))
        XCTAssertTrue(gate.shouldRenderFrame(at: 40.04, targetFPS: 60, idleGateEnabled: true, speedKmh: 0.0, powerWatts: 0.0, themeHasAmbientAnimation: false))
    }

    // MARK: - E2E_T1_A7_04 (F29)

    @MainActor
    func test_E2E_T1_A7_04_ERideNavigationRouteAndWeatherAlert() async throws {
        let originWGS = NavigationGeoPoint(latitude: 31.2304, longitude: 121.4737)
        let originGCJ = CoordinateTransform.wgs84ToGCJ02(originWGS)
        XCTAssertNotEqual(originGCJ.latitude, originWGS.latitude)
        XCTAssertNotEqual(originGCJ.longitude, originWGS.longitude)

        let destGCJ = NavigationGeoPoint(latitude: originGCJ.latitude + 0.005, longitude: originGCJ.longitude + 0.005)
        let mid1GCJ = NavigationGeoPoint(latitude: originGCJ.latitude + 0.0015, longitude: originGCJ.longitude + 0.0015)
        let mid2GCJ = NavigationGeoPoint(latitude: originGCJ.latitude + 0.0035, longitude: originGCJ.longitude + 0.0035)

        let tipsJSON = """
        {
          "status": "1",
          "tips": [
            {
              "id": "B001",
              "name": "陆家嘴地铁站",
              "address": "世纪大道1号",
              "location": "\(String(format: "%.6f,%.6f", destGCJ.longitude, destGCJ.latitude))"
            }
          ]
        }
        """
        let routeJSON = """
        {
          "status": "1",
          "route": {
            "paths": [
              {
                "distance": "1200",
                "cost": { "duration": "240" },
                "steps": [
                  {
                    "instruction": "沿世纪大道向东直行 300 米",
                    "road_name": "世纪大道",
                    "action": "直行",
                    "step_distance": "300",
                    "cost": { "duration": "60" },
                    "polyline": "\(String(format: "%.6f,%.6f", originGCJ.longitude, originGCJ.latitude));\(String(format: "%.6f,%.6f", mid1GCJ.longitude, mid1GCJ.latitude))"
                  },
                  {
                    "instruction": "左转进入银城中路",
                    "road_name": "银城中路",
                    "action": "左转",
                    "step_distance": "500",
                    "cost": { "duration": "100" },
                    "polyline": "\(String(format: "%.6f,%.6f", mid1GCJ.longitude, mid1GCJ.latitude));\(String(format: "%.6f,%.6f", mid2GCJ.longitude, mid2GCJ.latitude))"
                  },
                  {
                    "instruction": "到达目的地",
                    "road_name": "银城中路",
                    "action": "到达目的地",
                    "step_distance": "400",
                    "cost": { "duration": "80" },
                    "polyline": "\(String(format: "%.6f,%.6f", mid2GCJ.longitude, mid2GCJ.latitude));\(String(format: "%.6f,%.6f", destGCJ.longitude, destGCJ.latitude))"
                  }
                ]
              }
            ]
          }
        }
        """

        let transport: AmapWebServiceClient.DataTransport = { url in
            let path = url.path
            let payload: Data
            if path.contains("inputtips") {
                payload = Data(tipsJSON.utf8)
            } else if path.contains("direction") {
                payload = Data(routeJSON.utf8)
            } else {
                payload = Data()
            }
            let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
            return (payload, resp)
        }

        let secretStore = E2EFaultSecretStore()
        let logger = AppLogger()
        let client = AmapWebServiceClient(transport: transport, logger: logger, secretStore: secretStore)
        try client.saveAPIKey("amap-test-web-key-99999")

        let pois = try await client.searchPOI(query: "陆家嘴", around: originWGS)
        XCTAssertEqual(pois.count, 1)
        let dest = try XCTUnwrap(pois.first)

        let navEngine = CyclingNavigationEngine(client: client, logger: logger, secretStore: secretStore)
        try await navEngine.startNavigation(originWGS84: originWGS, destination: dest, mode: .ebike, simpleMode: true)

        XCTAssertNotNil(navEngine.activeRoute)
        XCTAssertEqual(navEngine.hudState?.status, .navigating)
        XCTAssertEqual(navEngine.hudState?.destinationName, "陆家嘴地铁站")
        XCTAssertEqual(navEngine.hudState?.maneuver, .turnLeft)
        XCTAssertFalse(navEngine.hudState?.projectedRoutePoints.isEmpty ?? true)

        navEngine.setSimpleMode(false)
        XCTAssertEqual(navEngine.hudState?.simpleMode, false)

        navEngine.stopNavigation()
        XCTAssertNil(navEngine.activeRoute)
        XCTAssertNil(navEngine.hudState)

        // Weather service parsing & precipitation alert
        let regeoJSON = #"{"status":"1","regeocode":{"addressComponent":{"adcode":"310115"}}}"#
        let liveRainJSON = #"{"status":"1","lives":[{"weather":"中雨","temperature":"19"}]}"#
        let castJSON = #"{"status":"1","forecasts":[{"casts":[{"date":"2026-12-05","dayweather":"阴","nightweather":"小雨"}]}]}"#

        let weatherService = AmapWeatherService(
            fetch: { path, params in
                if path.contains("regeo") {
                    return Data(regeoJSON.utf8)
                }
                let ext = params.first(where: { $0.0 == "extensions" })?.1
                return ext == "all" ? Data(castJSON.utf8) : Data(liveRainJSON.utf8)
            },
            logger: logger,
            secretStore: secretStore,
            uptimeClock: { 500.0 },
            localHour: { 14 }
        )

        await weatherService.refresh(gcj02: originGCJ)
        XCTAssertEqual(weatherService.current.conditionText, "中雨")
        XCTAssertEqual(weatherService.current.temperatureC, 19.0)
        XCTAssertEqual(weatherService.current.alertLevel, .rainingNow)
        XCTAssertTrue(weatherService.current.alertText.contains("中雨"))

        // Also check forecast rainLater when live is clear
        let laterAlert = AmapWeather.evaluate(
            live: AmapWeather.Live(weather: "多云", temperatureC: 20),
            today: AmapWeather.DayCast(date: "2026-12-05", dayWeather: "多云", nightWeather: "小雨"),
            localHour: 19
        )
        XCTAssertEqual(laterAlert.0, .rainLater)
    }

    // MARK: - E2E_T1_A7_05 (F30)

    func test_E2E_T1_A7_05_HTTPPreviewServerTokenFlowAndMJPEG() async throws {
        let server = HTTPPreviewServer()
        let selectedTheme = LockedBox<String?>(nil)
        let demoToggled = LockedBox<Bool?>(nil)
        let actionFired = LockedBox<String?>(nil)

        server.statusProvider = {
            HTTPPreviewServer.StatusPayload(
                theme: "cockpit",
                themeName: "GT 驾驶舱",
                demoMode: false,
                speedKmh: 38.4,
                rpm: 520,
                powerWatts: 960,
                voltage: 72.1,
                current: 13.3,
                batteryPercent: 84,
                ecuTempC: 32,
                motorTempC: 39,
                source: "controller.lingbo",
                bleStatus: "已连接",
                streamStatus: "推流中",
                dashboardConnected: true,
                rttMs: 9.5,
                streamFPS: 30,
                circumferenceMeters: 0.90
            )
        }
        server.logsProvider = { "[APP] Ready for preview\n" }
        server.onSelectTheme = { selectedTheme.set($0) }
        server.onToggleDemo = { demoToggled.set($0) }
        server.onAction = { actionFired.set($0) }

        server.start(port: 0)
        defer { server.stop() }

        let boundReady = await AsyncPoller.waitUntil(timeout: 3.0) {
            server.boundPort > 0
        }
        XCTAssertTrue(boundReady, "Expected HTTPPreviewServer to bind ephemeral port")
        let port = server.boundPort

        // 1. HTML index contains ERideDash branding & embedded RIDE_TOKEN
        let indexResp = try await HTTPClientHelper.get(port: port, path: "/")
        XCTAssertEqual(indexResp.statusCode, 200)
        let html = try XCTUnwrap(indexResp.bodyString)
        XCTAssertTrue(html.contains("ERideDash"))
        let token = try XCTUnwrap(HTTPClientHelper.extractSessionToken(fromHTML: html))
        XCTAssertEqual(token, server.sessionToken)

        // 2. Status & logs endpoints
        let statusResp = try await HTTPClientHelper.get(port: port, path: "/api/status")
        XCTAssertEqual(statusResp.statusCode, 200)
        let decodedStatus = try JSONDecoder().decode(HTTPPreviewServer.StatusPayload.self, from: statusResp.body)
        XCTAssertEqual(decodedStatus.speedKmh, 38.4, accuracy: 0.01)

        let logsResp = try await HTTPClientHelper.get(port: port, path: "/api/logs")
        XCTAssertEqual(logsResp.statusCode, 200)
        XCTAssertTrue(logsResp.bodyString?.contains("Ready for preview") ?? false)

        // 3. Authenticated POST commands
        let themePost = try await HTTPClientHelper.post(port: port, path: "/api/theme?name=hyper", token: token)
        XCTAssertEqual(themePost.statusCode, 200)
        let demoPost = try await HTTPClientHelper.post(port: port, path: "/api/demo?enabled=1", token: token)
        XCTAssertEqual(demoPost.statusCode, 200)
        let actionPost = try await HTTPClientHelper.post(port: port, path: "/api/action?name=wake", token: token)
        XCTAssertEqual(actionPost.statusCode, 200)

        let callbacksDelivered = await AsyncPoller.waitUntil(timeout: 2.0) {
            selectedTheme.get() == "hyper" && demoToggled.get() == true && actionFired.get() == "wake"
        }
        XCTAssertTrue(callbacksDelivered)

        // 4. Push rendered JPEG -> /frame.jpg + /stream MJPEG
        let renderer = DashboardRenderer()
        let cgImage = try XCTUnwrap(renderer.renderCGImage(
            themeID: "cockpit",
            signals: RenderSignals(snapshot: UnifiedRideSnapshot(speedKmh: 38.4, batteryPercent: 84)),
            screenProfile: DashScreenProfiles.standard848x480
        ))
        let jpeg = try XCTUnwrap(DashboardRenderer.encodeJPEG(cgImage, quality: 0.8))
        server.updateFrameJPEG(jpeg)

        let frameResp = try await HTTPClientHelper.get(port: port, path: "/frame.jpg")
        XCTAssertEqual(frameResp.statusCode, 200)
        XCTAssertEqual(frameResp.body, jpeg)

        let rawStreamData = try await readRawMJPEGStreamPart(port: port, expectedJPEG: jpeg, server: server)
        let rawTextPrefix = String(decoding: rawStreamData.prefix(256), as: UTF8.self)
        XCTAssertTrue(rawTextPrefix.contains("multipart/x-mixed-replace; boundary=erideframe"))
        XCTAssertTrue(rawTextPrefix.contains("--erideframe"))
        XCTAssertTrue(rawTextPrefix.contains("Content-Type: image/jpeg"))
        XCTAssertTrue(rawStreamData.range(of: jpeg) != nil)

        // Push a frame after client disconnect so server detects EOF/EPIPE on send and clears client count
        let clientCleared = await AsyncPoller.waitUntil(timeout: 3.0) {
            server.updateFrameJPEG(jpeg)
            return !server.hasActiveStreamClients
        }
        XCTAssertTrue(clientCleared)
    }

    private func readRawMJPEGStreamPart(port: UInt16, expectedJPEG: Data, server: HTTPPreviewServer) async throws -> Data {
        let nwPort = try XCTUnwrap(NWEndpoint.Port(rawValue: port))
        let conn = NWConnection(host: "127.0.0.1", port: nwPort, using: .tcp)
        let queue = DispatchQueue(label: "e2e.mjpeg.raw")
        let bufferBox = LockedBox<Data>(Data())
        let failBox = LockedBox<String?>(nil)

        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                let req = "GET /stream HTTP/1.1\r\nHost: 127.0.0.1:\(port)\r\nConnection: close\r\n\r\n"
                conn.send(content: Data(req.utf8), completion: .contentProcessed { err in
                    if let err {
                        failBox.set(err.localizedDescription)
                    }
                })
            case .failed(let err):
                failBox.set(err.localizedDescription)
            default:
                break
            }
        }

        @Sendable func pumpReceive() {
            conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                if let data, !data.isEmpty {
                    bufferBox.withValue { $0.append(data) }
                }
                if let error {
                    failBox.set(error.localizedDescription)
                    return
                }
                if !isComplete {
                    pumpReceive()
                }
            }
        }

        conn.start(queue: queue)
        pumpReceive()
        defer { conn.cancel() }

        let received = await AsyncPoller.waitUntil(timeout: 3.0) {
            failBox.get() != nil || bufferBox.get().range(of: expectedJPEG) != nil
        }
        XCTAssertTrue(server.hasActiveStreamClients)
        if let err = failBox.get() {
            XCTFail("MJPEG TCP stream failed: \(err)")
        }
        XCTAssertTrue(received, "Timed out waiting for MJPEG JPEG payload over /stream")
        return bufferBox.get()
    }

    // MARK: - E2E_T1_A7_06 (F27, F28)

    func test_E2E_T1_A7_06_All11ThemesRenderNonEmptyBuffersAcrossProfiles() throws {
        let descriptors = ThemeRegistry.allDescriptors
        XCTAssertEqual(descriptors.count, 11)
        XCTAssertTrue(descriptors.contains(where: { $0.id == "motopro" }))

        let renderer = DashboardRenderer()
        let snapshot = UnifiedRideSnapshot(
            uptime: 42.0,
            tripDistanceKm: 12.5,
            tripDurationSec: 1320,
            maxSpeedKmh: 56.0,
            avgSpeedKmh: 34.0,
            peakPowerWatts: 2200.0,
            peakRegenWatts: 350.0,
            speedKmh: 44.5,
            powerWatts: 1350.0,
            powerLevel: .sport,
            motorRPM: 620,
            busVoltageVolts: 72.8,
            lineCurrentAmps: 18.5,
            batteryPercent: 79.0,
            batteryVoltageVolts: 72.8,
            estimatedRangeKm: 48.0,
            tirePressure: TirePressureReading(frontPressureBar: 2.4, frontTemperatureC: 28, rearPressureBar: 2.6, rearTemperatureC: 30),
            navigation: NavigationHUDState(
                status: .navigating,
                destinationName: "世纪公园",
                maneuver: .turnRight,
                nextRoadName: "锦绣路",
                distanceToManeuverMeters: 180,
                remainingDistanceMeters: 2400,
                remainingDurationSeconds: 420
            ),
            weather: WeatherReading(conditionText: "小雨", temperatureC: 21, alertLevel: .rainingNow, alertText: "正在下小雨", alertSinceUptime: 38.0)
        )
        let signals = RenderSignals(snapshot: snapshot, maxSpeedScale: 80, maxPowerWatts: 3000, keepoutDebug: false, appearanceMode: .dark, nowUptime: 42.0)

        for profile in DashScreenProfiles.allPresets {
            for desc in descriptors {
                let pb = try XCTUnwrap(
                    renderer.renderPixelBuffer(themeID: desc.id, signals: signals, screenProfile: profile),
                    "Failed pixelBuffer render for theme \(desc.id) on profile \(profile.id)"
                )
                XCTAssertEqual(CVPixelBufferGetWidth(pb), profile.width)
                XCTAssertEqual(CVPixelBufferGetHeight(pb), profile.height)

                let cg = try XCTUnwrap(
                    renderer.renderCGImage(themeID: desc.id, signals: signals, screenProfile: profile),
                    "Failed CGImage render for theme \(desc.id) on profile \(profile.id)"
                )
                let jpeg = try XCTUnwrap(DashboardRenderer.encodeJPEG(cg, quality: 0.75))
                XCTAssertGreaterThan(jpeg.count, 1000, "Empty JPEG for theme \(desc.id) on profile \(profile.id)")
            }
        }
    }
}
