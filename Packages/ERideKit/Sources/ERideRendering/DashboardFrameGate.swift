import Foundation

/// Adaptive render frame gate that throttles idle frames at standstill (3 FPS static, 6 FPS ambient)
/// to avoid H.264 queue backlog while instantly waking up to 120 FPS on throttle, speed, or UI events.
public struct DashboardFrameGate: Sendable {
    public static let minFPS = 1
    public static let maxFPS = 120

    private var lastAllowedUptime: TimeInterval = -Double.infinity
    private var lastForcedWakeUptime: TimeInterval = -Double.infinity

    public init() {}

    public mutating func reset() {
        lastAllowedUptime = -Double.infinity
        lastForcedWakeUptime = -Double.infinity
    }

    public mutating func wakeImmediately(at now: TimeInterval) {
        guard now.isFinite else { return }
        lastForcedWakeUptime = now
    }

    public mutating func shouldRenderFrame(
        at now: TimeInterval,
        targetFPS: Int,
        idleGateEnabled: Bool,
        speedKmh: Double?,
        powerWatts: Double?,
        themeHasAmbientAnimation: Bool
    ) -> Bool {
        guard now.isFinite else { return false }

        let clampedFPS = max(Self.minFPS, min(Self.maxFPS, targetFPS))
        let speed = speedKmh.flatMap { $0.isFinite ? $0 : nil } ?? 0
        let power = powerWatts.flatMap { $0.isFinite ? $0 : nil } ?? 0

        let isActive = !idleGateEnabled
            || speed >= 0.6
            || abs(power) >= 80.0
            || (now - lastForcedWakeUptime) < 2.0

        let effectiveFPS: Double
        if isActive {
            effectiveFPS = Double(clampedFPS)
        } else {
            effectiveFPS = themeHasAmbientAnimation
                ? min(Double(clampedFPS), 6.0)
                : min(Double(clampedFPS), 3.0)
        }

        let interval = 1.0 / effectiveFPS
        guard now - lastAllowedUptime >= interval * 0.92 else { return false }
        lastAllowedUptime = now
        return true
    }
}
