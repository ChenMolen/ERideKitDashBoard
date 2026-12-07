import Foundation
import XCTest
@testable import ERideRendering

final class DashboardFrameGateTests: XCTestCase {
    func testIdleThrottlingAndImmediateWakeup() {
        var gate = DashboardFrameGate()

        // Standstill (0 km/h, 0 W) without ambient animation throttles to 3 FPS (~0.333s interval).
        XCTAssertTrue(gate.shouldRenderFrame(at: 10.00, targetFPS: 30, idleGateEnabled: true, speedKmh: 0, powerWatts: 0, themeHasAmbientAnimation: false))
        XCTAssertFalse(gate.shouldRenderFrame(at: 10.10, targetFPS: 30, idleGateEnabled: true, speedKmh: 0, powerWatts: 0, themeHasAmbientAnimation: false))
        XCTAssertTrue(gate.shouldRenderFrame(at: 10.35, targetFPS: 30, idleGateEnabled: true, speedKmh: 0, powerWatts: 0, themeHasAmbientAnimation: false))

        // Ambient animation theme throttles to 6 FPS (~0.167s interval).
        gate.reset()
        XCTAssertTrue(gate.shouldRenderFrame(at: 20.00, targetFPS: 30, idleGateEnabled: true, speedKmh: 0, powerWatts: 0, themeHasAmbientAnimation: true))
        XCTAssertFalse(gate.shouldRenderFrame(at: 20.08, targetFPS: 30, idleGateEnabled: true, speedKmh: 0, powerWatts: 0, themeHasAmbientAnimation: true))
        XCTAssertTrue(gate.shouldRenderFrame(at: 20.18, targetFPS: 30, idleGateEnabled: true, speedKmh: 0, powerWatts: 0, themeHasAmbientAnimation: true))

        // Immediate wake restores full target FPS for 2s even at standstill.
        gate.wakeImmediately(at: 20.20)
        XCTAssertTrue(gate.shouldRenderFrame(at: 20.22, targetFPS: 30, idleGateEnabled: true, speedKmh: 0, powerWatts: 0, themeHasAmbientAnimation: false))
    }

    func testSupports60And120FPSAndClampsBounds() {
        var gate = DashboardFrameGate()

        // 60 FPS (~16.6ms)
        XCTAssertTrue(gate.shouldRenderFrame(at: 1.000, targetFPS: 60, idleGateEnabled: true, speedKmh: 25, powerWatts: 400, themeHasAmbientAnimation: false))
        XCTAssertFalse(gate.shouldRenderFrame(at: 1.008, targetFPS: 60, idleGateEnabled: true, speedKmh: 25, powerWatts: 400, themeHasAmbientAnimation: false))
        XCTAssertTrue(gate.shouldRenderFrame(at: 1.017, targetFPS: 60, idleGateEnabled: true, speedKmh: 25, powerWatts: 400, themeHasAmbientAnimation: false))

        // 120 FPS (~8.33ms)
        gate.reset()
        XCTAssertTrue(gate.shouldRenderFrame(at: 2.000, targetFPS: 120, idleGateEnabled: true, speedKmh: 35, powerWatts: 900, themeHasAmbientAnimation: false))
        XCTAssertFalse(gate.shouldRenderFrame(at: 2.004, targetFPS: 120, idleGateEnabled: true, speedKmh: 35, powerWatts: 900, themeHasAmbientAnimation: false))
        XCTAssertTrue(gate.shouldRenderFrame(at: 2.009, targetFPS: 120, idleGateEnabled: true, speedKmh: 35, powerWatts: 900, themeHasAmbientAnimation: false))

        // Target FPS > 120 clamps to 120 FPS (~8.33ms interval).
        gate.reset()
        XCTAssertTrue(gate.shouldRenderFrame(at: 3.000, targetFPS: 240, idleGateEnabled: false, speedKmh: nil, powerWatts: nil, themeHasAmbientAnimation: false))
        XCTAssertFalse(gate.shouldRenderFrame(at: 3.005, targetFPS: 240, idleGateEnabled: false, speedKmh: nil, powerWatts: nil, themeHasAmbientAnimation: false))
        XCTAssertTrue(gate.shouldRenderFrame(at: 3.009, targetFPS: 240, idleGateEnabled: false, speedKmh: nil, powerWatts: nil, themeHasAmbientAnimation: false))
    }
}
