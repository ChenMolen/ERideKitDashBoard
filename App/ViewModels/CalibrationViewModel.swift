import ERideCore
import ERideDomain
import Foundation

/// 当前车辆的通用车速与等效周长校准 ViewModel（支持 GPS 稳态校准与 100m 直线标定）。
@MainActor
final class CalibrationViewModel: ObservableObject {
    @Published private(set) var isGPSRecording: Bool = false
    @Published private(set) var gpsElapsedSeconds: TimeInterval = 0
    @Published private(set) var gpsSteadySampleCount: Int = 0
    @Published private(set) var gpsTotalPairedAttempts: Int = 0
    @Published private(set) var gpsTrackDistanceMeters: Double = 0
    @Published private(set) var gpsTotalMotorRevolutions: Double = 0
    @Published private(set) var gpsLiveEstimatedC: Double?
    @Published private(set) var gpsLastRejectHint: String = "等待开始校准"
    @Published private(set) var gpsLiveRPM: Int = 0
    @Published private(set) var gpsLiveControllerSpeedKmh: Double = 0
    @Published private(set) var gpsHasExportableSamples: Bool = false
    @Published private(set) var lastGPSResult: GPSSpeedCalibrator.Result?

    @Published private(set) var isManualRecording: Bool = false
    @Published private(set) var manualSampleCount: Int = 0
    @Published private(set) var manualElapsedSeconds: TimeInterval = 0
    @Published private(set) var manualAccumulatedRevolutions: Double = 0
    @Published private(set) var manualLastRPM: Int = 0
    @Published private(set) var manualResult: CircumferenceCalibrator.CalibrationResult?

    weak var container: AppContainer?

    var isCalibrating: Bool {
        isGPSRecording || isManualRecording
    }

    func refreshCalibrators(gpsCalibrator: GPSSpeedCalibrator, manualCalibrator: CircumferenceCalibrator) {
        isGPSRecording = gpsCalibrator.isRecording
        gpsElapsedSeconds = gpsCalibrator.elapsedSeconds
        gpsSteadySampleCount = gpsCalibrator.steadySampleCount
        gpsTotalPairedAttempts = gpsCalibrator.totalPairedAttempts
        gpsTrackDistanceMeters = gpsCalibrator.gpsTrackDistanceMeters
        gpsTotalMotorRevolutions = gpsCalibrator.totalMotorRevolutions
        gpsLiveEstimatedC = gpsCalibrator.liveEstimatedCircumferenceM
        gpsLastRejectHint = gpsCalibrator.lastRejectHint
        gpsLiveRPM = gpsCalibrator.liveRPM
        gpsLiveControllerSpeedKmh = gpsCalibrator.liveControllerSpeedKmh
        gpsHasExportableSamples = gpsCalibrator.hasExportableSamples

        isManualRecording = manualCalibrator.isRecording
        manualSampleCount = manualCalibrator.sampleCount
        manualElapsedSeconds = manualCalibrator.elapsedSeconds
        manualAccumulatedRevolutions = manualCalibrator.accumulatedRevolutions
        manualLastRPM = manualCalibrator.lastRPM
    }

    func setLastGPSResult(_ result: GPSSpeedCalibrator.Result?) {
        lastGPSResult = result
    }

    func setManualResult(_ result: CircumferenceCalibrator.CalibrationResult?) {
        manualResult = result
    }

    func startGPSCalibration() {
        container?.startGPSCalibration()
    }

    @discardableResult
    func stopGPSCalibration() -> GPSSpeedCalibrator.Result? {
        container?.stopGPSCalibration()
    }

    func applyGPSResult(_ result: GPSSpeedCalibrator.Result) {
        container?.applyGPSCalibrationResult(result)
    }

    func exportGPSSamplesCSV() -> String {
        container?.exportGPSSamplesCSV() ?? ""
    }

    func startManual100m() {
        manualResult = nil
        container?.startManual100mCalibration()
    }

    @discardableResult
    func stopManual100m(knownDistanceMeters: Double) -> CircumferenceCalibrator.CalibrationResult? {
        let res = container?.stopManual100mCalibration(knownDistanceMeters: knownDistanceMeters)
        manualResult = res
        return res
    }

    func applyManualResult(_ result: CircumferenceCalibrator.CalibrationResult) {
        container?.applyManual100mCalibration(result)
    }

    func updateCircumference(_ value: Double, summary: String? = nil) {
        container?.updateActiveVehicleCircumference(value, summary: summary)
    }

    func restorePreviousCircumference() {
        container?.restoreActiveVehiclePreviousCircumference()
    }
}
