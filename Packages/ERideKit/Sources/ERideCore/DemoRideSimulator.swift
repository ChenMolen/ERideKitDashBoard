import Foundation
import ERideDomain

/// Vendor-neutral ride simulator producing `UnifiedRideSnapshot` frames,
/// cold-start safe when `activeProfile == nil`.
public final class DemoRideSimulator: @unchecked Sendable {
    private let lock = NSLock()
    private var startUptime: TimeInterval
    private var distanceKm: Double = 12.64
    private var durationSec: TimeInterval = 20 * 60 + 45
    private var maxSpeedKmh: Double = 64.5
    private var peakPowerW: Double = 2850
    private var peakRegenW: Double = 720
    private var lastUptime: TimeInterval = 0
    private var speedHistory: [Double] = [18, 26, 35, 42, 48, 52, 56, 49, 44, 48, 54, 62, 58, 48, 46, 48]
    private var lastHistoryUptime: TimeInterval = 0

    public init(startUptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        self.startUptime = startUptime
    }

    public func reset(nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.withLock {
            startUptime = nowUptime
            distanceKm = 0
            durationSec = 0
            maxSpeedKmh = 0
            peakPowerW = 0
            peakRegenW = 0
            speedHistory = [0]
            lastUptime = startUptime
            lastHistoryUptime = startUptime
        }
    }

    public func nextSnapshot(
        nowUptime: TimeInterval,
        profile: VehicleProfile?,
        dashboardConnected: Bool = false,
        dashboardStatusText: String = "未推流",
        navSimpleMode: Bool = false,
        activeNavigation: NavigationHUDState? = nil
    ) -> UnifiedRideSnapshot {
        nextSnapshot(
            nowUptime: nowUptime,
            circumferenceMeters: profile?.calibration.circumferenceMeters ?? CalibrationSpec.defaultCircumferenceMeters,
            maxSpeedScale: profile?.scale.maxSpeedScale ?? 80,
            maxPowerWatts: profile?.scale.maxPowerWatts ?? 3000.0,
            batteryPlatform: profile?.batteryPack.platform ?? .v48,
            dashboardConnected: dashboardConnected,
            dashboardStatusText: dashboardStatusText,
            navSimpleMode: navSimpleMode,
            activeNavigation: activeNavigation
        )
    }

    public func nextSnapshot(
        nowUptime: TimeInterval,
        circumferenceMeters: Double,
        maxSpeedScale: Int,
        maxPowerWatts: Double,
        batteryPlatform: BatteryVoltagePlatform = .v48,
        dashboardConnected: Bool,
        dashboardStatusText: String,
        navSimpleMode: Bool,
        activeNavigation: NavigationHUDState?
    ) -> UnifiedRideSnapshot {
        lock.withLock {
            let dt = lastUptime > 0 ? max(0.01, min(0.25, nowUptime - lastUptime)) : 0.05
            lastUptime = nowUptime
            let rawElapsed = max(0, nowUptime - startUptime)
            let t = rawElapsed.truncatingRemainder(dividingBy: 26.0)

            let topTarget = min(Double(max(40, maxSpeedScale)) * 0.92, 74.0)
            let cruiseTarget = min(Double(max(40, maxSpeedScale)) * 0.60, 48.0)
            let ratedPower = max(500.0, maxPowerWatts)

            let speed: Double
            let powerW: Double
            let longG: Double
            let leanDeg: Double

            switch t {
            case 0..<5:
                let p = t / 5.0
                speed = cruiseTarget + sin(p * .pi * 2) * 2.2
                powerW = 1480 + sin(p * .pi * 2) * 240
                longG = 0.08 + sin(p * .pi * 2) * 0.08
                leanDeg = sin(p * .pi * 2) * 8.0
            case 5..<11:
                let p = (t - 5.0) / 6.0
                let eased = 0.5 - 0.5 * cos(p * .pi)
                speed = cruiseTarget + (topTarget - cruiseTarget) * eased
                powerW = 1500 + (ratedPower * 1.08 - 1500) * sin(p * .pi * 0.85)
                longG = 0.25 + 0.42 * sin(p * .pi)
                leanDeg = 16.0 * sin(p * .pi)
            case 11..<15:
                let p = (t - 11.0) / 4.0
                speed = topTarget - sin(p * .pi) * 1.8
                powerW = ratedPower * 0.96 + sin(p * .pi * 4) * 180
                longG = 0.14
                leanDeg = -18.0 * sin(p * .pi)
            case 15..<20:
                let p = (t - 15.0) / 5.0
                let eased = 0.5 - 0.5 * cos(p * .pi)
                speed = topTarget - (topTarget - 14.0) * eased
                powerW = -760 * sin(p * .pi)
                longG = -0.38 * sin(p * .pi)
                leanDeg = -10.0 * sin(p * .pi)
            default:
                let p = (t - 20.0) / 6.0
                let eased = 0.5 - 0.5 * cos(p * .pi)
                speed = 14.0 + (cruiseTarget - 14.0) * eased
                powerW = 900 + 1350 * sin(p * .pi * 0.9)
                longG = 0.34 * sin(p * .pi)
                leanDeg = 6.0 * sin(p * .pi)
            }

            distanceKm += (speed / 3600.0) * dt
            durationSec += dt
            maxSpeedKmh = max(maxSpeedKmh, speed)
            peakPowerW = max(peakPowerW, powerW)
            if powerW < 0 { peakRegenW = max(peakRegenW, abs(powerW)) }

            if nowUptime - lastHistoryUptime >= 0.6 {
                lastHistoryUptime = nowUptime
                speedHistory.append(speed)
                if speedHistory.count > 60 { speedHistory.removeFirst() }
            }

            let safeC = max(0.20, circumferenceMeters)
            let rpm = Int((speed * 1000.0 / (safeC * 60.0)).rounded())
            let nominalV = Double(batteryPlatform == .auto ? 48 : batteryPlatform.rawValue)
            let baseV = nominalV * 1.11
            let idc = powerW / max(40.0, baseV)
            let vdc = baseV - idc * 0.045

            let simNav: NavigationHUDState
            if let activeNavigation {
                simNav = activeNavigation
            } else {
                let remManeuver = max(20.0, 260.0 - t * 9.0)
                simNav = NavigationHUDState(
                    status: .navigating,
                    simpleMode: navSimpleMode,
                    destinationName: "科技园南区",
                    maneuver: t < 13 ? .turnLeft : .turnRight,
                    nextRoadName: t < 13 ? "阜荣街辅路" : "滨海大道辅路",
                    instruction: t < 13 ? "前方左转进入阜荣街辅路" : "前方右转进入滨海大道辅路",
                    distanceToManeuverMeters: remManeuver,
                    remainingDistanceMeters: max(1200, 7500 - distanceKm * 120),
                    remainingDurationSeconds: 23 * 60,
                    headingDegrees: (128 + t * 4).truncatingRemainder(dividingBy: 360),
                    projectedRoutePoints: [
                        ProjectedRoutePoint(x: 0.0, y: -0.65),
                        ProjectedRoutePoint(x: 0.0, y: -0.15),
                        ProjectedRoutePoint(x: 0.0, y: 0.35),
                        ProjectedRoutePoint(x: t < 13 ? -0.45 : 0.45, y: 0.42),
                        ProjectedRoutePoint(x: t < 13 ? -0.65 : 0.65, y: 0.72)
                    ],
                    isRerouting: false,
                    darkMapImageData: nil
                )
            }

            let simOrigin = TelemetryOrigin(domain: .simulator, pluginID: "core.simulator", displayLabel: "演示模拟")
            let ownership = FieldOwnershipMap(owners: [
                .speed: simOrigin,
                .power: simOrigin,
                .batteryPercent: simOrigin,
                .batteryVoltage: simOrigin,
                .range: simOrigin,
                .controllerTemp: simOrigin,
                .motorTemp: simOrigin
            ])

            let powerFraction = max(0.0, min(1.0, powerW / ratedPower))
            let level = PowerFXState.classifyPowerLevel(
                powerW: powerW,
                hasPowerData: true,
                powerFraction: powerFraction,
                speedKmh: speed
            )

            return UnifiedRideSnapshot(
                timestamp: Date(),
                uptime: nowUptime,
                isSimulated: true,
                tripDistanceKm: distanceKm,
                tripDurationSec: durationSec,
                maxSpeedKmh: maxSpeedKmh,
                avgSpeedKmh: max(18.0, speed * 0.76),
                peakPowerWatts: peakPowerW,
                peakRegenWatts: peakRegenW,
                tripEnergyWh: distanceKm * 28.0,
                effectiveWhPerKm: 28.0,
                circumferenceMeters: safeC,
                speedHistory: speedHistory,
                primaryOrigin: simOrigin,
                ownership: ownership,
                speedKmh: speed,
                powerWatts: powerW,
                powerLevel: level,
                motorRPM: rpm,
                busVoltageVolts: vdc,
                lineCurrentAmps: idc,
                controllerTempC: 34.0 + max(0.0, powerW) / 450.0,
                motorTempC: 41.0 + max(0.0, powerW) / 380.0,
                batteryPercent: 84.0,
                batteryVoltageVolts: vdc,
                batteryNominalVoltage: nominalV,
                batteryIsEstimated: true,
                batteryOrigin: simOrigin,
                estimatedRangeKm: 56.4,
                rangeMode: .dynamicMeasuredWhPerKm,
                altitudeMeters: 42.0 + sin(t * 0.3) * 4.5,
                headingDegrees: (128.0 + t * 5.0).truncatingRemainder(dividingBy: 360),
                gpsAccuracyMeters: 4.2,
                hasGPSFix: true,
                leanAngleDeg: leanDeg,
                longitudinalG: longG,
                lateralG: leanDeg / 45.0 * 0.5,
                controllerConnected: false,
                controllerDeviceName: "ERIDE-DEMO",
                controllerFrameRateHz: 5.0,
                displayConnected: dashboardConnected,
                displayProjectionActive: dashboardConnected,
                displayStatusText: dashboardStatusText,
                navigation: simNav
            )
        }
    }
}
