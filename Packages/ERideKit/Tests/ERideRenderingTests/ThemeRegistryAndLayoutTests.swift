import CoreGraphics
import ERideDomain
import Foundation
import XCTest
@testable import ERideRendering

final class ThemeRegistryAndLayoutTests: XCTestCase {
    func testThemeRegistryRegistersAll11ThemesAndCaseInsensitiveLookup() {
        let descriptors = ThemeRegistry.allDescriptors
        XCTAssertEqual(descriptors.count, 11)
        XCTAssertEqual(Set(descriptors.map(\.id)).count, 11)

        let expectedIDs = [
            "navhud", "cockpit", "kinetik", "blade", "aurora",
            "hyper", "motopro", "cyber", "track", "daylight", "purespeed"
        ]
        XCTAssertEqual(descriptors.map(\.id), expectedIDs)

        XCTAssertEqual(ThemeRegistry.descriptor(forID: "motoPro")?.id, "motopro")
        XCTAssertEqual(ThemeRegistry.descriptor(forID: "navHud")?.id, "navhud")
        XCTAssertEqual(ThemeRegistry.descriptor(forID: "pureSpeed")?.id, "purespeed")
        XCTAssertEqual(ThemeRegistry.descriptor(forID: "  DAYLIGHT ")?.isLightAppearance, true)
        XCTAssertNil(ThemeRegistry.descriptor(forID: "nonexistent_theme"))
        XCTAssertEqual(ThemeRegistry.resolvedDescriptor(forID: "nonexistent_theme").id, ThemeRegistry.defaultThemeID)
    }

    func testScreenProfilesPresetsAndLookup() {
        XCTAssertEqual(DashScreenProfiles.allPresets.count, 4)
        XCTAssertEqual(DashScreenProfiles.compact480x272.width, 480)
        XCTAssertEqual(DashScreenProfiles.compact480x272.height, 272)
        XCTAssertEqual(DashScreenProfiles.standard848x480, DashScreenProfile.standard848x480)
        XCTAssertEqual(DashScreenProfiles.wide1024x600.maxFps, 60)
        XCTAssertEqual(DashScreenProfiles.ultraWide1024x480.width, 1024)
        XCTAssertEqual(DashScreenProfiles.ultraWide1024x480.height, 480)

        XCTAssertEqual(DashScreenProfiles.preset(forID: "screen.480x272")?.width, 480)
        XCTAssertEqual(DashScreenProfiles.preset(forID: "SCREEN.1024X600")?.height, 600)
        XCTAssertNil(DashScreenProfiles.preset(forID: "unknown"))
    }

    func testReactiveLayoutMinimumStrokeWidthEnforcedAcrossAllProfiles() {
        for profile in DashScreenProfiles.allPresets {
            let metrics = DashScaleMetrics(screenProfile: profile)
            let thinRef = metrics.clampedReferenceStroke(0.5)
            let outputPx = metrics.outputStrokeWidth(forReferenceWidth: 0.5)
            XCTAssertGreaterThanOrEqual(outputPx + 1e-6, DashScaleMetrics.minOutputStrokeWidth, "Stroke < 1.4px on \(profile.id)")
            XCTAssertGreaterThanOrEqual(thinRef, metrics.minReferenceStrokeWidth)
        }

        let compactMetrics = DashScaleMetrics(screenProfile: DashScreenProfiles.compact480x272)
        XCTAssertEqual(compactMetrics.outputStrokeWidth(forReferenceWidth: 1.0), 1.4, accuracy: 0.01)

        let ultraWideMetrics = DashScaleMetrics(screenProfile: DashScreenProfiles.ultraWide1024x480)
        XCTAssertEqual(ultraWideMetrics.uniformScale, 1.0, accuracy: 0.001)
        XCTAssertEqual(ultraWideMetrics.offsetX, (1024.0 - 848.0) * 0.5, accuracy: 0.01)
        XCTAssertEqual(ultraWideMetrics.offsetY, 0.0, accuracy: 0.01)
    }

    func testRenderPowerFXHandlesOptionalAndNonFiniteInputsSafely() {
        var fx = RenderPowerFX()
        let emptySnap = UnifiedRideSnapshot()
        fx.step(snapshot: emptySnap, maxSpeedScale: 80, maxPowerWatts: 3000, nowUptime: 1.0)
        XCTAssertEqual(fx.displayedSpeed, 0)
        XCTAssertEqual(fx.powerFraction, 0)
        XCTAssertEqual(fx.powerLevel, .idle)
        XCTAssertFalse(fx.redlineActive)

        let highSnap = UnifiedRideSnapshot(
            speedKmh: 72.0,
            powerWatts: 2800.0,
            longitudinalG: 0.45
        )
        for stepIdx in 1...40 {
            fx.step(snapshot: highSnap, maxSpeedScale: 80, maxPowerWatts: 3000, nowUptime: 1.0 + Double(stepIdx) * 0.05)
        }
        XCTAssertGreaterThan(fx.displayedSpeed, 68.0)
        XCTAssertGreaterThan(fx.powerFraction, 0.82)
        XCTAssertTrue(fx.redlineActive)
        XCTAssertEqual(fx.powerLevel, .max)

        let nanSnap = UnifiedRideSnapshot(
            speedKmh: .nan,
            powerWatts: .infinity,
            longitudinalG: -.nan
        )
        fx.step(snapshot: nanSnap, maxSpeedScale: 80, maxPowerWatts: 3000, nowUptime: 5.0)
        XCTAssertTrue(fx.displayedSpeed.isFinite)
        XCTAssertTrue(fx.displayedPowerW.isFinite)
        XCTAssertTrue(fx.powerFraction.isFinite)

        let ramp0 = RenderPowerFX.powerRampRGBA(fraction: 0.0)
        let ramp1 = RenderPowerFX.powerRampRGBA(fraction: 1.0)
        XCTAssertLessThan(ramp0.r, ramp1.r)
    }
}
