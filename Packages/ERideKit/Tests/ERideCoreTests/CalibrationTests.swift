import Foundation
import XCTest
@testable import ERideCore
import ERideDomain

final class CalibrationTests: XCTestCase {
    func testCircumferenceCalibratorExactIntegral() throws {
        let cal = CircumferenceCalibrator()
        cal.startRecording()
        // Constant 300 rpm (= 5 rev/sec) for 20s -> 100.0 rev; distance 126.0m -> C = 1.2600m
        for i in 0...40 {
            cal.recordControllerSample(rpm: 300, uptime: 100.0 + Double(i) * 0.5)
        }
        let res = try XCTUnwrap(cal.stopRecording(knownDistanceMeters: 126.0))
        XCTAssertEqual(res.totalRevolutions, 100.0, accuracy: 0.01)
        XCTAssertEqual(res.computedCircumferenceMeters, 1.26, accuracy: 0.001)
    }

    func testGPSSpeedCalibratorTripleCrossCheckAndHeadingDeduplication() throws {
        let cal = GPSSpeedCalibrator()
        let trueEffectiveC = 0.840
        let oldConfiguredC = 1.260

        cal.startRecording(nowUptime: 100.0)

        var t = 100.0
        var lat = 39.900000
        let lon = 116.400000
        let metersPerDegLat = 111_132.0

        func simulateSteadySegment(speedKmh: Double, seconds: Int) {
            let speedMs = speedKmh / 3.6
            let rpm = Int((speedKmh * 1000.0 / (60.0 * trueEffectiveC)).rounded())
            for _ in 0..<seconds {
                for sub in 0..<5 {
                    let bt = t + Double(sub) * 0.2
                    let oldSpeed = Double(rpm) * oldConfiguredC * 60.0 / 1000.0
                    cal.recordControllerSample(rpm: rpm, speedKmh: oldSpeed, uptime: bt)
                }
                t += 1.0
                lat += speedMs / metersPerDegLat
                let coord = NavigationGeoPoint(latitude: lat, longitude: lon)
                cal.recordGPSSample(
                    speedKmh: speedKmh,
                    speedAccuracyMs: 0.4,
                    horizontalAccuracyM: 5.0,
                    hasValidFix: true,
                    coordinate: coord,
                    uptime: t,
                    currentCircumferenceMeters: oldConfiguredC,
                    nowUnix: 1_700_000_000 + t
                )
                // Duplicate heading callbacks at same GPS uptime must be deduplicated
                cal.recordGPSSample(
                    speedKmh: speedKmh,
                    speedAccuracyMs: 0.4,
                    horizontalAccuracyM: 5.0,
                    hasValidFix: true,
                    coordinate: coord,
                    uptime: t,
                    currentCircumferenceMeters: oldConfiguredC,
                    nowUnix: 1_700_000_000 + t + 0.1
                )
            }
        }

        simulateSteadySegment(speedKmh: 18.0, seconds: 12)
        simulateSteadySegment(speedKmh: 0.0, seconds: 8)
        simulateSteadySegment(speedKmh: 32.0, seconds: 12)
        simulateSteadySegment(speedKmh: 48.0, seconds: 12)

        let res = try XCTUnwrap(cal.stopAndAnalyze(currentCircumferenceMeters: oldConfiguredC))
        XCTAssertEqual(res.confidence, .high)
        XCTAssertEqual(res.recommendedCircumferenceM, trueEffectiveC, accuracy: 0.015)
        XCTAssertEqual(res.olsCircumferenceM, trueEffectiveC, accuracy: 0.015)
        XCTAssertGreaterThan(res.rSquared, 0.99)
        XCTAssertLessThan(res.relativeSpreadPercent, 2.0)

        let distC = try XCTUnwrap(res.distanceCircumferenceM)
        XCTAssertEqual(distC, trueEffectiveC, accuracy: 0.03)
        let agree = try XCTUnwrap(res.distanceAgreementPercent)
        XCTAssertLessThan(agree, 4.0)
        XCTAssertEqual(res.speedBands.count, 3)
        XCTAssertLessThanOrEqual(res.totalRawSampleCount, 46)

        let csv = cal.exportSamplesCSV()
        XCTAssertTrue(csv.hasPrefix("unix_time,uptime,rpm_mean_1s"))
        XCTAssertTrue(csv.contains("0.84"))
    }

    func testFiltersRejectBadSamplesAndIQROutlierResilience() throws {
        let cal1 = GPSSpeedCalibrator()
        cal1.startRecording(nowUptime: 200.0)

        // Rapid acceleration
        for i in 0..<8 {
            let t = 200.0 + Double(i) * 0.2
            cal1.recordControllerSample(rpm: 200 + i * 60, speedKmh: 30, uptime: t)
        }
        cal1.recordGPSSample(speedKmh: 25, speedAccuracyMs: 0.5, horizontalAccuracyM: 5.0, hasValidFix: true, coordinate: nil, uptime: 201.5, currentCircumferenceMeters: 1.26)

        // Low speed (< 12 km/h)
        for i in 0..<10 {
            cal1.recordControllerSample(rpm: 150, speedKmh: 11, uptime: 210.0 + Double(i) * 0.2)
        }
        cal1.recordGPSSample(speedKmh: 8, speedAccuracyMs: 0.4, horizontalAccuracyM: 5.0, hasValidFix: true, coordinate: nil, uptime: 211.8, currentCircumferenceMeters: 1.26)

        // Bad horizontal accuracy (> 15m)
        for i in 0..<10 {
            cal1.recordControllerSample(rpm: 400, speedKmh: 30, uptime: 220.0 + Double(i) * 0.2)
        }
        cal1.recordGPSSample(speedKmh: 30, speedAccuracyMs: 0.4, horizontalAccuracyM: 28.0, hasValidFix: true, coordinate: nil, uptime: 221.8, currentCircumferenceMeters: 1.26)

        // Bad speed accuracy (> 1.8 m/s)
        cal1.recordGPSSample(speedKmh: 30, speedAccuracyMs: 3.2, horizontalAccuracyM: 6.0, hasValidFix: true, coordinate: nil, uptime: 222.8, currentCircumferenceMeters: 1.26)

        XCTAssertEqual(cal1.steadySampleCount, 0)
        XCTAssertNil(cal1.stopAndAnalyze(currentCircumferenceMeters: 1.26))
        let csv = cal1.exportSamplesCSV()
        XCTAssertTrue(csv.contains("加减速中"))
        XCTAssertTrue(csv.contains("车速偏低"))
        XCTAssertTrue(csv.contains("GPS 精度不足"))
        XCTAssertTrue(csv.contains("GPS 测速抖动"))

        // IQR outlier resilience
        let cal2 = GPSSpeedCalibrator()
        cal2.startRecording(nowUptime: 300.0)
        var t = 300.0
        for idx in 0..<25 {
            let rpm = 450
            for sub in 0..<5 {
                cal2.recordControllerSample(rpm: rpm, speedKmh: 34, uptime: t + Double(sub) * 0.2)
            }
            t += 1.0
            let normalSpeed = Double(rpm) * 1.24 * 60.0 / 1000.0
            let gpsSpeed: Double
            if idx == 5 { gpsSpeed = 56.0 }
            else if idx == 12 { gpsSpeed = 16.0 }
            else if idx == 19 { gpsSpeed = 52.0 }
            else { gpsSpeed = normalSpeed + Double((idx % 3) - 1) * 0.15 }
            cal2.recordGPSSample(speedKmh: gpsSpeed, speedAccuracyMs: 0.4, horizontalAccuracyM: 5.0, hasValidFix: true, coordinate: nil, uptime: t, currentCircumferenceMeters: 1.26)
        }
        let res = try XCTUnwrap(cal2.stopAndAnalyze(currentCircumferenceMeters: 1.26))
        XCTAssertEqual(res.recommendedCircumferenceM, 1.24, accuracy: 0.015)
        XCTAssertLessThan(res.relativeSpreadPercent, 2.5)
    }

    func testLowConfidenceNonLinearAndProfileCalibrationPersistence() throws {
        let cal = GPSSpeedCalibrator()
        cal.startRecording(nowUptime: 400.0)
        var t = 400.0
        let noisyPairs: [(Int, Double)] = [
            (250, 14.0), (260, 26.0), (300, 16.0), (350, 38.0),
            (400, 22.0), (450, 48.0), (500, 25.0), (550, 54.0),
            (600, 30.0), (650, 62.0)
        ]
        for (rpm, gpsSpd) in noisyPairs {
            for sub in 0..<8 {
                cal.recordControllerSample(rpm: rpm, speedKmh: 30, uptime: t + Double(sub) * 0.2)
            }
            t += 1.6
            cal.recordGPSSample(speedKmh: gpsSpd, speedAccuracyMs: 0.5, horizontalAccuracyM: 6.0, hasValidFix: true, coordinate: nil, uptime: t, currentCircumferenceMeters: 1.26)
            t += 2.0
        }
        let res = try XCTUnwrap(cal.stopAndAnalyze(currentCircumferenceMeters: 1.26))
        XCTAssertEqual(res.confidence, .low)
        XCTAssertTrue(res.diagnosisTitle.contains("暂不建议"))

        // ProfileStore calibration persistence & rollback
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ERideCalProfile-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = ProfileStore(baseDirectory: dir)
        var profile = VehicleProfile.template(name: "标定测试车")
        store.add(profile)

        profile.calibration.previousCircumferenceMeters = profile.calibration.circumferenceMeters
        profile.calibration.circumferenceMeters = 0.842
        profile.calibration.lastCalibrationSummary = "GPS 校准测试"
        store.update(profile)

        let reloaded = try XCTUnwrap(ProfileStore(baseDirectory: dir).profile(for: profile.id))
        XCTAssertEqual(reloaded.calibration.circumferenceMeters, 0.842, accuracy: 0.0001)
        XCTAssertEqual(reloaded.calibration.previousCircumferenceMeters, CalibrationSpec.defaultCircumferenceMeters, accuracy: 0.0001)
    }

    func testGPSSpeedCalibratorRejectsNaNAndInfinityAndNonMonotonicControllerUptime() {
        let cal = GPSSpeedCalibrator()
        cal.startRecording(nowUptime: 0.0)

        // Zero startUptime must remain anchored at 0.0
        cal.recordControllerSample(rpm: 450, speedKmh: 28.0, uptime: 0.0)
        cal.recordControllerSample(rpm: 450, speedKmh: 28.0, uptime: 1.0)
        XCTAssertEqual(cal.elapsedSeconds, 1.0, accuracy: 0.001)

        // Feed monotonic controller samples up to t = 2.0 (total 2.0s * 7.5 rev/s = 15.0 rev)
        cal.recordControllerSample(rpm: 450, speedKmh: 28.0, uptime: 2.0)
        // Out-of-order controller sample (uptime <= newest) must be rejected without double-counting
        cal.recordControllerSample(rpm: 900, speedKmh: 60.0, uptime: 1.0)
        cal.recordControllerSample(rpm: 450, speedKmh: 28.0, uptime: 2.0)
        XCTAssertEqual(cal.totalMotorRevolutions, 15.0, accuracy: 0.01)

        // Feed NaN and Infinity GPS samples -> must be rejected and never pollute CSV or result
        for i in 0..<10 {
            let t = 2.1 + Double(i) * 0.5
            cal.recordControllerSample(rpm: 450, speedKmh: 28.0, uptime: t)
            cal.recordGPSSample(
                speedKmh: .nan,
                speedAccuracyMs: .nan,
                horizontalAccuracyM: .nan,
                hasValidFix: true,
                coordinate: NavigationGeoPoint(latitude: .nan, longitude: .nan),
                uptime: t + 0.05,
                currentCircumferenceMeters: 1.26
            )
        }
        cal.recordGPSSample(
            speedKmh: .infinity,
            speedAccuracyMs: -.infinity,
            horizontalAccuracyM: .infinity,
            hasValidFix: true,
            coordinate: nil,
            uptime: 8.0,
            currentCircumferenceMeters: 1.26
        )

        XCTAssertEqual(cal.steadySampleCount, 0)
        XCTAssertNil(cal.stopAndAnalyze(currentCircumferenceMeters: 1.26))
        let csv = cal.exportSamplesCSV().lowercased()
        XCTAssertFalse(csv.contains("nan"))
        XCTAssertFalse(csv.contains("inf"))
    }

    func testCircumferenceCalibratorIgnoresOutOfOrderAndDuplicateUptime() throws {
        let cal = CircumferenceCalibrator()
        cal.startRecording()

        // 600 rpm = 10 rev/s
        cal.appendSample(rpm: 600, uptime: 10.0)
        cal.appendSample(rpm: 600, uptime: 10.0) // duplicate -> ignored
        cal.appendSample(rpm: 600, uptime: 11.0) // +10 rev
        cal.appendSample(rpm: 600, uptime: 9.0)  // out-of-order -> ignored
        cal.appendSample(rpm: 600, uptime: 12.0) // +10 rev (total 20 rev, not 40)

        let res = try XCTUnwrap(cal.stopRecording(knownDistanceMeters: 20.0))
        XCTAssertEqual(res.totalRevolutions, 20.0, accuracy: 0.01)
        XCTAssertEqual(res.sampleCount, 3)
        XCTAssertEqual(res.durationSeconds, 2.0, accuracy: 0.001)
        XCTAssertEqual(res.computedCircumferenceMeters, 1.0, accuracy: 0.001)
    }
}
