import CoreGraphics
import ERideDomain
import Foundation
import PluginControllerLingbo
import PluginVehicleNinebot

/// 极薄 15–30Hz 仪表画面预览状态：仅被 `DashboardPreviewCanvasView` 与 `FullscreenDashboardView` 订阅，
/// 彻底与文本遥测卡片、主页面布局、车库及设置页隔离，确保 120Hz ProMotion 丝滑滚动。
@MainActor
final class DashboardPreviewStore: ObservableObject {
    @Published private(set) var previewImage: CGImage?
    @Published private(set) var screenProfile: DashScreenProfile = .standard848x480

    func updatePreviewImage(_ image: CGImage) {
        previewImage = image
    }

    func updateScreenProfile(_ profile: DashScreenProfile) {
        if screenProfile != profile {
            screenProfile = profile
        }
    }
}

/// 节流后的遥测数据与硬件明细 ViewModel（不含 15–30Hz `previewImage`），仅由最小叶子卡片订阅。
@MainActor
final class TelemetryViewModel: ObservableObject {
    /// 隔离的高频画面预览子状态（更新它不会触发 `TelemetryViewModel.objectWillChange`）。
    let previewStore = DashboardPreviewStore()

    @Published private(set) var snapshot = UnifiedRideSnapshot()
    @Published private(set) var displayStats = DisplayStats()
    @Published private(set) var controllerStats: (hz: Double, valid: Int, badCRC: Int) = (0, 0, 0)
    @Published private(set) var latestGPS: LocationMotionProvider.GPSReading?
    @Published private(set) var ninebotTelemetry = NinebotVehicleTelemetry()
    @Published private(set) var lingboTelemetry: LingboTelemetry?
    @Published private(set) var lingboBasicInfo: LingboBasicInfo?
    @Published private(set) var vehicleHeadKeepaliveReplies: Int = 0

    var screenProfile: DashScreenProfile {
        previewStore.screenProfile
    }

    func updatePreviewImage(_ image: CGImage) {
        previewStore.updatePreviewImage(image)
    }

    func updateSnapshot(_ next: UnifiedRideSnapshot) {
        if snapshot != next {
            snapshot = next
        }
    }

    func updateDisplayStats(_ stats: DisplayStats) {
        if displayStats != stats {
            displayStats = stats
        }
    }

    func updateControllerStats(hz: Double, valid: Int, badCRC: Int) {
        let roundedHz = (hz * 10.0).rounded() / 10.0
        if abs(controllerStats.hz - roundedHz) >= 0.05
            || controllerStats.valid != valid
            || controllerStats.badCRC != badCRC {
            controllerStats = (roundedHz, valid, badCRC)
        }
    }

    func updateGPS(_ reading: LocationMotionProvider.GPSReading) {
        if let prev = latestGPS {
            let fixChanged = prev.hasValidFix != reading.hasValidFix
            let speedChanged = abs(prev.speedKmh - reading.speedKmh) >= 0.2
            let accChanged = abs(prev.horizontalAccuracy - reading.horizontalAccuracy) >= 1.5
            let altChanged = abs(prev.altitudeMeters - reading.altitudeMeters) >= 1.0
            let coordMoved: Bool = {
                switch (prev.coordinate, reading.coordinate) {
                case (let a?, let b?):
                    return abs(a.latitude - b.latitude) >= 0.00003 || abs(a.longitude - b.longitude) >= 0.00003
                case (nil, nil):
                    return false
                default:
                    return true
                }
            }()
            guard fixChanged || speedChanged || accChanged || altChanged || coordMoved else {
                return
            }
        }
        latestGPS = reading
    }

    func updateScreenProfile(_ profile: DashScreenProfile) {
        previewStore.updateScreenProfile(profile)
    }

    func updateNinebotTelemetry(_ telemetry: NinebotVehicleTelemetry) {
        if ninebotTelemetry != telemetry {
            ninebotTelemetry = telemetry
        }
    }

    func updateLingboTelemetry(_ telemetry: LingboTelemetry?, basicInfo: LingboBasicInfo?) {
        if lingboTelemetry != telemetry {
            lingboTelemetry = telemetry
        }
        if lingboBasicInfo != basicInfo {
            lingboBasicInfo = basicInfo
        }
    }

    func updateVehicleHeadKeepaliveReplies(_ count: Int) {
        if vehicleHeadKeepaliveReplies != count {
            vehicleHeadKeepaliveReplies = count
        }
    }

    func clearHardwareTelemetry() {
        if ninebotTelemetry != NinebotVehicleTelemetry() {
            ninebotTelemetry = NinebotVehicleTelemetry()
        }
        if lingboTelemetry != nil {
            lingboTelemetry = nil
        }
        if lingboBasicInfo != nil {
            lingboBasicInfo = nil
        }
        if controllerStats.hz != 0 || controllerStats.valid != 0 || controllerStats.badCRC != 0 {
            controllerStats = (0, 0, 0)
        }
        if displayStats != DisplayStats() {
            displayStats = DisplayStats()
        }
        if vehicleHeadKeepaliveReplies != 0 {
            vehicleHeadKeepaliveReplies = 0
        }
    }
}
