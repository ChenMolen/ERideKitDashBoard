import CoreGraphics
import CoreVideo
import ERideDomain
import Foundation
import XCTest
@testable import ERideRendering

final class RendererSnapshotTests: XCTestCase {
    private func makeRichSnapshot(
        speed: Double = 48.2,
        powerW: Double = 1520,
        simpleNav: Bool = false,
        uptime: TimeInterval = 205.0
    ) -> UnifiedRideSnapshot {
        UnifiedRideSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            uptime: uptime,
            isSimulated: false,
            tripDistanceKm: 12.64,
            tripDurationSec: 20 * 60 + 45,
            maxSpeedKmh: 64.5,
            avgSpeedKmh: 36.8,
            peakPowerWatts: 2850,
            peakRegenWatts: 720,
            tripEnergyWh: 195.0,
            effectiveWhPerKm: 28.0,
            circumferenceMeters: 1.26,
            speedHistory: [14, 22, 31, 39, 46, 52, 49, 44, 48, 55, 62, 58, 51, 48],
            primaryOrigin: TelemetryOrigin(domain: .controller, pluginID: "ctrl.test", displayLabel: "电控 BLE"),
            speedKmh: speed,
            powerWatts: powerW,
            powerLevel: .sport,
            motorRPM: Int((speed * 1000.0 / (1.26 * 60.0)).rounded()),
            busVoltageVolts: 53.2,
            lineCurrentAmps: powerW / 53.2,
            controllerTempC: 34,
            motorTempC: 42,
            batteryPercent: 84,
            batteryVoltageVolts: 53.2,
            batteryIsEstimated: false,
            estimatedRangeKm: 56.4,
            altitudeMeters: 42,
            headingDegrees: 128,
            hasGPSFix: true,
            leanAngleDeg: 12,
            longitudinalG: 0.34,
            vehicleHeadConnected: true,
            controllerConnected: true,
            controllerDeviceName: "CTRL-X1",
            displayConnected: true,
            tirePressure: TirePressureReading(
                frontPressureBar: 2.4,
                frontTemperatureC: 26,
                rearPressureBar: 2.6,
                rearTemperatureC: 29
            ),
            navigation: NavigationHUDState(
                status: .navigating,
                simpleMode: simpleNav,
                destinationName: "科技园南区",
                maneuver: .turnLeft,
                nextRoadName: "阜荣街辅路",
                instruction: "左转进入阜荣街辅路",
                distanceToManeuverMeters: 100,
                remainingDistanceMeters: 7500,
                remainingDurationSeconds: 23 * 60,
                headingDegrees: 128,
                projectedRoutePoints: [
                    .init(x: 0.0, y: -0.65),
                    .init(x: 0.0, y: 0.32),
                    .init(x: -0.5, y: 0.35),
                    .init(x: -0.5, y: 0.72)
                ],
                isRerouting: false,
                darkMapImageData: nil
            ),
            weather: WeatherReading(
                conditionText: "小雨",
                temperatureC: 17,
                alertLevel: .rainingNow,
                alertText: "正在下小雨 · 注意路滑",
                alertSinceUptime: 200.0
            )
        )
    }

    func testAll11ThemesAcrossAll4ScreenProfilesWithRichAndNilHardwareSnapshots() throws {
        let renderer = DashboardRenderer()
        let richSnap = makeRichSnapshot()
        let emptySnap = UnifiedRideSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            uptime: 10.0,
            isSimulated: false
        )

        var cruiseFX = RenderPowerFX()
        cruiseFX.displayedSpeed = 48.2
        cruiseFX.displayedPowerW = 1520
        cruiseFX.displayedG = 0.34
        cruiseFX.powerFraction = 1520.0 / 3000.0
        cruiseFX.peakHoldFraction = 0.85
        cruiseFX.powerLevel = .sport
        cruiseFX.animTime = 1.6

        let nilFX = RenderPowerFX()

        for profile in DashScreenProfiles.allPresets {
            for descriptor in ThemeRegistry.allDescriptors {
                // 1. Rich telemetry + keepout debug
                let richSignals = RenderSignals(
                    snapshot: richSnap,
                    maxSpeedScale: 80,
                    maxPowerWatts: 3000,
                    keepoutDebug: true,
                    nowUptime: 205.0
                )
                let richRC = DashRenderContext(screenProfile: profile, signals: richSignals, fx: cruiseFX)

                let richPB = try XCTUnwrap(
                    renderer.renderPixelBuffer(themeID: descriptor.id, context: richRC),
                    "Rich CVPixelBuffer failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(CVPixelBufferGetWidth(richPB), profile.width)
                XCTAssertEqual(CVPixelBufferGetHeight(richPB), profile.height)

                let richImg = try XCTUnwrap(
                    renderer.renderCGImage(themeID: descriptor.id, context: richRC),
                    "Rich CGImage failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(richImg.width, profile.width)
                XCTAssertEqual(richImg.height, profile.height)

                // 2. All-nil hardware fixed-skeleton placeholder snapshot
                let emptySignals = RenderSignals(
                    snapshot: emptySnap,
                    maxSpeedScale: 80,
                    maxPowerWatts: 3000,
                    keepoutDebug: false,
                    nowUptime: 10.0
                )
                let emptyRC = DashRenderContext(screenProfile: profile, signals: emptySignals, fx: nilFX)

                let emptyPB = try XCTUnwrap(
                    renderer.renderPixelBuffer(themeID: descriptor.id, context: emptyRC),
                    "Empty CVPixelBuffer failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(CVPixelBufferGetWidth(emptyPB), profile.width)
                XCTAssertEqual(CVPixelBufferGetHeight(emptyPB), profile.height)

                let emptyImg = try XCTUnwrap(
                    renderer.renderCGImage(themeID: descriptor.id, context: emptyRC),
                    "Empty CGImage failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(emptyImg.width, profile.width)
                XCTAssertEqual(emptyImg.height, profile.height)

                if profile.id == DashScreenProfiles.standard848x480.id {
                    let png = try XCTUnwrap(DashboardRenderer.encodePNG(richImg))
                    XCTAssertGreaterThan(png.count, 4_000, "Theme \(descriptor.id) PNG unexpectedly tiny")
                    let jpg = try XCTUnwrap(DashboardRenderer.encodeJPEG(richImg, quality: 0.8))
                    XCTAssertGreaterThan(jpg.count, 2_500, "Theme \(descriptor.id) JPEG unexpectedly tiny")
                }
            }
        }
    }

    func testRedlineSimpleNavAndWeatherTPMSSmoke() throws {
        let renderer = DashboardRenderer()
        let redSnap = makeRichSnapshot(speed: 74.0, powerW: 3150, simpleNav: false, uptime: 205.0)
        var redFX = RenderPowerFX()
        redFX.displayedSpeed = 74.0
        redFX.displayedPowerW = 3150
        redFX.displayedG = 0.62
        redFX.powerFraction = 1.0
        redFX.redlineActive = true
        redFX.redlineGlow = 1.0
        redFX.powerLevel = .max
        redFX.animTime = 2.4

        let redSignals = RenderSignals(snapshot: redSnap, maxSpeedScale: 80, maxPowerWatts: 3000, keepoutDebug: true, nowUptime: 205.0)
        let redImg = try XCTUnwrap(renderer.renderCGImage(themeID: "cockpit", context: DashRenderContext(signals: redSignals, fx: redFX)))
        XCTAssertEqual(redImg.width, 848)
        XCTAssertEqual(redImg.height, 480)

        let simpleSnap = makeRichSnapshot(speed: 43.0, powerW: 1620, simpleNav: true, uptime: 205.0)
        let simpleSignals = RenderSignals(snapshot: simpleSnap, maxSpeedScale: 80, maxPowerWatts: 3000, keepoutDebug: false, nowUptime: 205.0)
        for themeID in ["navhud", "cockpit", "purespeed", "daylight"] {
            let img = try XCTUnwrap(renderer.renderCGImage(themeID: themeID, signals: simpleSignals))
            XCTAssertEqual(img.width, 848)
            XCTAssertEqual(img.height, 480)
        }
    }

    func testDisplayFrameCVPixelBufferRoundTripAndDynamicResizing() throws {
        let renderer = DashboardRenderer()
        let signals = RenderSignals(snapshot: makeRichSnapshot(), nowUptime: 205.0)

        for profile in DashScreenProfiles.allPresets {
            let frame = try XCTUnwrap(renderer.renderFrame(themeID: "motopro", signals: signals, screenProfile: profile))
            XCTAssertEqual(frame.width, profile.width)
            XCTAssertEqual(frame.height, profile.height)
            XCTAssertEqual(frame.pixelFormat, .bgra32)

            let extracted = try XCTUnwrap(DashboardRenderer.pixelBuffer(from: frame))
            XCTAssertEqual(CVPixelBufferGetWidth(extracted), profile.width)
            XCTAssertEqual(CVPixelBufferGetHeight(extracted), profile.height)
        }

        // Non-CVPixelBuffer AnyObject must safely return nil without crashing.
        let invalidFrame = DisplayFrame(
            width: 100,
            height: 100,
            bytesPerRow: 400,
            timestampUptime: 1.0,
            nativeBuffer: NSString(string: "not-a-pixel-buffer")
        )
        XCTAssertNil(DashboardRenderer.pixelBuffer(from: invalidFrame))
    }

    func testExtremeFiniteAndNonFiniteTelemetryAcrossAll11ThemesDoesNotCrash() throws {
        let renderer = DashboardRenderer()
        let extremeSnap = UnifiedRideSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            uptime: 100.0,
            isSimulated: false,
            tripDistanceKm: 1e20,
            tripDurationSec: 1e20,
            maxSpeedKmh: 1e25,
            avgSpeedKmh: 1e20,
            peakPowerWatts: 1e25,
            peakRegenWatts: 1e20,
            tripEnergyWh: 1e20,
            effectiveWhPerKm: 1e20,
            circumferenceMeters: 2.0,
            speedHistory: [0, 1e20, .nan, .infinity, 1e25],
            primaryOrigin: TelemetryOrigin(domain: .controller, pluginID: "ctrl.extreme", displayLabel: "EXTREME"),
            speedKmh: 1e25,
            powerWatts: 1e25,
            powerLevel: .max,
            motorRPM: Int.max,
            busVoltageVolts: 1e20,
            lineCurrentAmps: 1e20,
            controllerTempC: 1e20,
            motorTempC: 1e20,
            batteryPercent: 100.0,
            batteryVoltageVolts: 1e20,
            estimatedRangeKm: 1e20,
            altitudeMeters: 1e20,
            headingDegrees: 359.0,
            longitudinalG: 1e20,
            vehicleHeadConnected: true,
            controllerConnected: true
        )

        let nonFiniteSnap = UnifiedRideSnapshot(
            timestamp: Date(timeIntervalSince1970: 1_700_000_000),
            uptime: .nan,
            isSimulated: false,
            tripDistanceKm: .infinity,
            tripDurationSec: .nan,
            maxSpeedKmh: .nan,
            avgSpeedKmh: -.infinity,
            peakPowerWatts: .infinity,
            peakRegenWatts: .nan,
            speedHistory: [.nan, .infinity, -.infinity],
            speedKmh: .infinity,
            powerWatts: .nan,
            busVoltageVolts: .nan,
            lineCurrentAmps: -.infinity,
            controllerTempC: .infinity,
            motorTempC: -.infinity,
            batteryPercent: .nan,
            estimatedRangeKm: .infinity,
            altitudeMeters: .nan,
            headingDegrees: .nan,
            longitudinalG: .infinity
        )

        let profiles = [DashScreenProfiles.standard848x480, DashScreenProfiles.compact480x272]
        for profile in profiles {
            for descriptor in ThemeRegistry.allDescriptors {
                let extremeSignals = RenderSignals(
                    snapshot: extremeSnap,
                    maxSpeedScale: Int.max,
                    maxPowerWatts: 1e25,
                    keepoutDebug: true,
                    nowUptime: 100.0
                )
                var extremeFX = RenderPowerFX()
                extremeFX.displayedSpeed = 1e25
                extremeFX.displayedPowerW = 1e25
                extremeFX.displayedG = 1e20
                extremeFX.powerFraction = 1.0
                extremeFX.peakHoldFraction = 1.0
                extremeFX.redlineActive = true
                extremeFX.redlineGlow = 1.0
                let extremeRC = DashRenderContext(screenProfile: profile, signals: extremeSignals, fx: extremeFX)

                let pb1 = try XCTUnwrap(
                    renderer.renderPixelBuffer(themeID: descriptor.id, context: extremeRC),
                    "Extreme finite pixel buffer failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(CVPixelBufferGetWidth(pb1), profile.width)
                XCTAssertEqual(CVPixelBufferGetHeight(pb1), profile.height)

                let img1 = try XCTUnwrap(
                    renderer.renderCGImage(themeID: descriptor.id, context: extremeRC),
                    "Extreme finite CGImage failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(img1.width, profile.width)
                XCTAssertEqual(img1.height, profile.height)

                // Also exercise step() path with extreme values and non-finite values.
                let pbStepped = try XCTUnwrap(
                    renderer.renderPixelBuffer(themeID: descriptor.id, signals: extremeSignals, screenProfile: profile),
                    "Stepped extreme render failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(CVPixelBufferGetWidth(pbStepped), profile.width)

                let nonFiniteSignals = RenderSignals(
                    snapshot: nonFiniteSnap,
                    maxSpeedScale: 0,
                    maxPowerWatts: .infinity,
                    keepoutDebug: false,
                    nowUptime: .nan
                )
                var nanFX = RenderPowerFX()
                nanFX.displayedSpeed = .nan
                nanFX.displayedPowerW = .infinity
                nanFX.displayedG = -.infinity
                let nanRC = DashRenderContext(screenProfile: profile, signals: nonFiniteSignals, fx: nanFX)

                let img2 = try XCTUnwrap(
                    renderer.renderCGImage(themeID: descriptor.id, context: nanRC),
                    "Non-finite CGImage failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(img2.width, profile.width)
                XCTAssertEqual(img2.height, profile.height)

                let pb2 = try XCTUnwrap(
                    renderer.renderPixelBuffer(themeID: descriptor.id, signals: nonFiniteSignals, screenProfile: profile),
                    "Non-finite stepped render failed for \(descriptor.id) @ \(profile.id)"
                )
                XCTAssertEqual(CVPixelBufferGetWidth(pb2), profile.width)
            }
        }
    }
}
