import Foundation
import ERideDomain

/// Pure-Foundation gauge animation and power feedback state machine.
/// Drives smoothed speed needles, thermal/power ramp, peak hold, and redline glow.
public struct PowerFXState: Sendable {
    public var displayedSpeed: Double = 0
    public var displayedPowerW: Double = 0
    public var displayedG: Double = 0
    public var displayedLeanDeg: Double = 0

    /// Normalized positive power ratio in [0, 1].
    public var powerFraction: Double = 0
    /// Normalized regenerative braking ratio in [0, 1].
    public var regenFraction: Double = 0
    /// Peak hold marker in [0, 1] with delayed decay.
    public var peakHoldFraction: Double = 0
    /// Redline glow intensity in [0, 1].
    public var redlineGlow: Double = 0
    public var redlineActive: Bool = false
    /// Continuous animation clock in seconds.
    public var animTime: Double = 0
    /// Distance-driven wheel phase for rotating HUD elements.
    public var wheelPhase: Double = 0
    public var powerLevel: PowerLevel = .idle

    private var peakHoldTimer: Double = 0
    private var lastUptime: Double = 0

    public init() {}

    public mutating func reset() {
        self = PowerFXState()
    }

    public mutating func step(
        snapshot: UnifiedRideSnapshot,
        maxSpeedScale: Int,
        maxPowerWatts: Double,
        nowUptime: TimeInterval
    ) {
        let dt: Double
        if lastUptime <= 0 || !nowUptime.isFinite {
            dt = 1.0 / 30.0
        } else {
            dt = max(0.004, min(0.2, nowUptime - lastUptime))
        }
        if nowUptime.isFinite {
            lastUptime = nowUptime
        }
        animTime += dt

        let targetSpeed = snapshot.speedKmh.flatMap { $0.isFinite ? max(0, $0) : nil } ?? 0
        let hasPowerData = snapshot.powerWatts?.isFinite == true
        let targetPowerW = snapshot.powerWatts.flatMap { $0.isFinite ? $0 : nil } ?? 0
        let targetG = snapshot.longitudinalG.flatMap { $0.isFinite ? $0 : nil } ?? 0
        let targetLean = snapshot.leanAngleDeg.flatMap { $0.isFinite ? $0 : nil } ?? 0

        // Speed damping: responsive acceleration (tau=0.065s), smooth settle (tau=0.10s)
        let speedTau = targetSpeed >= displayedSpeed ? 0.065 : 0.10
        let speedAlpha = 1.0 - exp(-dt / speedTau)
        displayedSpeed += (targetSpeed - displayedSpeed) * speedAlpha
        if displayedSpeed < 0.08 && targetSpeed < 0.1 {
            displayedSpeed = 0
        }

        // Power attack / release time constants
        let powerTau = targetPowerW >= displayedPowerW ? 0.055 : 0.16
        let powerAlpha = 1.0 - exp(-dt / powerTau)
        displayedPowerW += (targetPowerW - displayedPowerW) * powerAlpha

        // Longitudinal G and lean angle smoothing
        let imuAlpha = 1.0 - exp(-dt / 0.12)
        displayedG += (targetG - displayedG) * imuAlpha
        displayedLeanDeg += (targetLean - displayedLeanDeg) * imuAlpha

        // Wheel phase progression
        let metersPerSec = displayedSpeed / 3.6
        wheelPhase += metersPerSec * dt * 0.45

        // Normalized forward power and regen fractions
        let maxP = max(500.0, maxPowerWatts.isFinite ? maxPowerWatts : 3000.0)
        if hasPowerData {
            powerFraction = max(0, min(1, displayedPowerW / maxP))
            regenFraction = max(0, min(1, -displayedPowerW / (maxP * 0.45)))
        } else {
            powerFraction = max(0, min(1, displayedG / 0.65))
            regenFraction = max(0, min(1, -displayedG / 0.65))
        }

        // Peak hold (1.2s hold followed by 0.35/s decay)
        if powerFraction >= peakHoldFraction {
            peakHoldFraction = powerFraction
            peakHoldTimer = 1.2
        } else {
            peakHoldTimer = max(0, peakHoldTimer - dt)
            if peakHoldTimer <= 0 {
                peakHoldFraction = max(powerFraction, peakHoldFraction - dt * 0.35)
            }
        }

        // Power level classification
        powerLevel = Self.classifyPowerLevel(
            powerW: displayedPowerW,
            hasPowerData: hasPowerData,
            powerFraction: powerFraction,
            speedKmh: displayedSpeed
        )

        // Redline threshold: speed >= 80% full scale OR power >= 82% rated max
        let speedRatio = displayedSpeed / Double(max(40, maxSpeedScale))
        redlineActive = speedRatio >= 0.80 || powerFraction >= 0.82
        let targetGlow = redlineActive
            ? min(1.0, max((speedRatio - 0.75) * 4.0, (powerFraction - 0.78) * 4.5))
            : 0.0
        let glowAlpha = 1.0 - exp(-dt / (redlineActive ? 0.12 : 0.25))
        redlineGlow += (targetGlow - redlineGlow) * glowAlpha
    }

    public static func classifyPowerLevel(
        powerW: Double,
        hasPowerData: Bool,
        powerFraction: Double,
        speedKmh: Double
    ) -> PowerLevel {
        if hasPowerData && powerW < -60 { return .regen }
        if speedKmh < 0.5 && powerFraction < 0.04 { return .idle }
        if powerFraction >= 0.82 { return .max }
        if powerFraction >= 0.58 { return .boost }
        if powerFraction >= 0.28 { return .sport }
        return .eco
    }

    /// Thermal power ramp RGB using pure Double channels: cyan -> emerald -> amber -> orange -> red -> hot pink.
    public static func powerRampRGBA(fraction: Double) -> (r: Double, g: Double, b: Double) {
        let f = max(0, min(1, fraction.isFinite ? fraction : 0))
        let stops: [(Double, Double, Double, Double)] = [
            (0.00, 0.06, 0.82, 0.96),
            (0.32, 0.20, 0.90, 0.58),
            (0.55, 0.99, 0.74, 0.14),
            (0.76, 1.00, 0.42, 0.12),
            (0.90, 0.99, 0.18, 0.24),
            (1.00, 1.00, 0.16, 0.52)
        ]
        for i in 0..<(stops.count - 1) {
            let a = stops[i]
            let b = stops[i + 1]
            if f >= a.0 && f <= b.0 {
                let t = (f - a.0) / max(0.0001, b.0 - a.0)
                return (
                    a.1 + (b.1 - a.1) * t,
                    a.2 + (b.2 - a.2) * t,
                    a.3 + (b.3 - a.3) * t
                )
            }
        }
        return (1.0, 0.16, 0.52)
    }
}
