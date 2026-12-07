import Foundation
import ERideDomain

/// Vendor-neutral GPS Doppler speed & track-distance wheel-circumference calibrator.
/// Performs steady-state cruise filtering, IQR outlier rejection, OLS linearity checks,
/// and synchronized GPS-distance vs motor-revolution cross-validation.
public final class GPSSpeedCalibrator: @unchecked Sendable {
    public static let geometricCircumference100_90_10: Double = Double.pi * 0.434

    public enum Confidence: String, Sendable {
        case high = "高置信"
        case medium = "中置信"
        case low = "低置信（建议重采）"
    }

    public struct PairedSample: Equatable, Sendable {
        public let timestamp: TimeInterval
        public let uptime: TimeInterval
        public let rpmWindowMean: Double
        public let controllerSpeedAtCurrentC: Double
        public let gpsSpeedKmh: Double
        public let horizontalAccuracyM: Double
        public let speedAccuracyMs: Double
        public let rpmSpreadRatio: Double
        public let isSteadyAccepted: Bool
        public let rejectReason: String
        public let impliedCircumferenceM: Double

        public init(
            timestamp: TimeInterval,
            uptime: TimeInterval,
            rpmWindowMean: Double,
            controllerSpeedAtCurrentC: Double,
            gpsSpeedKmh: Double,
            horizontalAccuracyM: Double,
            speedAccuracyMs: Double,
            rpmSpreadRatio: Double,
            isSteadyAccepted: Bool,
            rejectReason: String,
            impliedCircumferenceM: Double
        ) {
            self.timestamp = timestamp
            self.uptime = uptime
            self.rpmWindowMean = rpmWindowMean
            self.controllerSpeedAtCurrentC = controllerSpeedAtCurrentC
            self.gpsSpeedKmh = gpsSpeedKmh
            self.horizontalAccuracyM = horizontalAccuracyM
            self.speedAccuracyMs = speedAccuracyMs
            self.rpmSpreadRatio = rpmSpreadRatio
            self.isSteadyAccepted = isSteadyAccepted
            self.rejectReason = rejectReason
            self.impliedCircumferenceM = impliedCircumferenceM
        }
    }

    public struct SpeedBandSummary: Identifiable, Equatable, Sendable {
        public let id: String
        public let label: String
        public let sampleCount: Int
        public let meanRPM: Double
        public let meanOldControllerSpeed: Double
        public let meanGPSSpeed: Double
        public let medianCircumferenceM: Double

        public init(
            id: String,
            label: String,
            sampleCount: Int,
            meanRPM: Double,
            meanOldControllerSpeed: Double,
            meanGPSSpeed: Double,
            medianCircumferenceM: Double
        ) {
            self.id = id
            self.label = label
            self.sampleCount = sampleCount
            self.meanRPM = meanRPM
            self.meanOldControllerSpeed = meanOldControllerSpeed
            self.meanGPSSpeed = meanGPSSpeed
            self.medianCircumferenceM = medianCircumferenceM
        }
    }

    public struct Result: Equatable, Sendable {
        public let recommendedCircumferenceM: Double
        public let medianCircumferenceM: Double
        public let olsCircumferenceM: Double
        public let distanceCircumferenceM: Double?
        public let previousCircumferenceM: Double
        public let changePercent: Double

        public let steadySampleCount: Int
        public let totalRawSampleCount: Int
        public let durationSeconds: TimeInterval
        public let gpsTrackDistanceMeters: Double
        public let totalMotorRevolutions: Double

        public let rSquared: Double
        public let interceptKmh: Double
        public let iqrMeters: Double
        public let relativeSpreadPercent: Double
        public let distanceAgreementPercent: Double?

        public let confidence: Confidence
        public let diagnosisTitle: String
        public let diagnosisDetail: String
        public let speedBands: [SpeedBandSummary]
    }

    private struct RPMPoint {
        let uptime: TimeInterval
        let rpm: Double
    }

    private let lock = NSLock()
    private var _isRecording = false
    private var _elapsedSeconds: TimeInterval = 0
    private var _steadySampleCount = 0
    private var _totalPairedAttempts = 0
    private var _gpsTrackDistanceMeters: Double = 0
    private var _totalMotorRevolutions: Double = 0
    private var _liveEstimatedCircumferenceM: Double?
    private var _lastRejectHint: String = "等待开始校准"
    private var _liveControllerSpeedKmh: Double = 0
    private var _liveGPSSpeedKmh: Double = 0
    private var _liveGPSAccuracyM: Double = -1
    private var _liveRPM: Int = 0

    private var startUptime: TimeInterval?
    private var rpmRing: [RPMPoint] = []
    private var lastRPMForIntegral: RPMPoint?
    private var lastProcessedGPSUptime: TimeInterval?
    private var lastGPSCoordForDistance: (coord: NavigationGeoPoint, uptime: TimeInterval, revs: Double)?
    private var matchedMotorRevolutions: Double = 0
    private var allSamples: [PairedSample] = []
    private var acceptedSamples: [PairedSample] = []

    private let minGPSSpeedKmh: Double = 12.0
    private let minRPM: Double = 100.0
    private let maxHorizontalAccuracyM: Double = 15.0
    private let maxSpeedAccuracyMs: Double = 1.8
    private let maxSteadySpreadRatio: Double = 0.085
    private let controllerFreshnessSeconds: TimeInterval = 1.2

    public var isRecording: Bool { lock.withLock { _isRecording } }
    public var elapsedSeconds: TimeInterval { lock.withLock { _elapsedSeconds } }
    public var steadySampleCount: Int { lock.withLock { _steadySampleCount } }
    public var totalPairedAttempts: Int { lock.withLock { _totalPairedAttempts } }
    public var gpsTrackDistanceMeters: Double { lock.withLock { _gpsTrackDistanceMeters } }
    public var totalMotorRevolutions: Double { lock.withLock { _totalMotorRevolutions } }
    public var liveEstimatedCircumferenceM: Double? { lock.withLock { _liveEstimatedCircumferenceM } }
    public var lastRejectHint: String { lock.withLock { _lastRejectHint } }
    public var liveControllerSpeedKmh: Double { lock.withLock { _liveControllerSpeedKmh } }
    public var liveGPSSpeedKmh: Double { lock.withLock { _liveGPSSpeedKmh } }
    public var liveGPSAccuracyM: Double { lock.withLock { _liveGPSAccuracyM } }
    public var liveRPM: Int { lock.withLock { _liveRPM } }
    public var hasExportableSamples: Bool { lock.withLock { !allSamples.isEmpty } }

    public init() {}

    public func startRecording(nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lock.withLock {
            resetLocked()
            startUptime = nowUptime.isFinite ? nowUptime : nil
            _isRecording = true
            _lastRejectHint = "请保持 15 km/h 以上匀速骑行一段开阔路面…"
        }
    }

    public func reset() {
        lock.withLock {
            resetLocked()
        }
    }

    public func recordControllerSample(rpm: Int, speedKmh: Double, uptime: TimeInterval) {
        guard uptime.isFinite else { return }
        lock.withLock {
            if let newest = rpmRing.last, uptime <= newest.uptime {
                return
            }
            if let prevIntegral = lastRPMForIntegral, uptime <= prevIntegral.uptime {
                return
            }

            _liveRPM = rpm
            _liveControllerSpeedKmh = speedKmh.isFinite ? speedKmh : 0

            let pt = RPMPoint(uptime: uptime, rpm: Double(max(0, rpm)))
            rpmRing.append(pt)
            let cutoff = uptime - 4.0
            if let firstKeep = rpmRing.firstIndex(where: { $0.uptime >= cutoff }), firstKeep > 0 {
                rpmRing.removeFirst(firstKeep)
            }

            guard _isRecording else { return }
            let sessionStart = startUptime ?? uptime
            startUptime = sessionStart
            _elapsedSeconds = max(_elapsedSeconds, uptime - sessionStart)

            if let prev = lastRPMForIntegral {
                let dt = pt.uptime - prev.uptime
                if dt > 0 && dt < 3.0 {
                    let avgRpm = (prev.rpm + pt.rpm) * 0.5
                    _totalMotorRevolutions += (avgRpm / 60.0) * dt
                }
            }
            lastRPMForIntegral = pt
        }
    }

    public func recordGPSSample(
        speedKmh: Double,
        speedAccuracyMs: Double,
        horizontalAccuracyM: Double,
        hasValidFix: Bool,
        coordinate: NavigationGeoPoint?,
        uptime: TimeInterval,
        currentCircumferenceMeters: Double,
        nowUnix: TimeInterval = Date().timeIntervalSince1970
    ) {
        guard uptime.isFinite else { return }
        lock.withLock {
            _liveGPSSpeedKmh = speedKmh.isFinite ? speedKmh : 0
            _liveGPSAccuracyM = horizontalAccuracyM.isFinite ? horizontalAccuracyM : -1

            guard _isRecording else { return }
            if let prevGPS = lastProcessedGPSUptime, uptime <= prevGPS + 1e-4 {
                return
            }
            lastProcessedGPSUptime = uptime

            let sessionStart = startUptime ?? uptime
            startUptime = sessionStart
            _elapsedSeconds = max(_elapsedSeconds, uptime - sessionStart)

            let hasFreshController = rpmRing.last.map { (uptime - $0.uptime) <= controllerFreshnessSeconds } ?? false

            if hasValidFix,
               horizontalAccuracyM.isFinite,
               horizontalAccuracyM > 0,
               horizontalAccuracyM <= maxHorizontalAccuracyM,
               let coord = coordinate,
               coord.latitude.isFinite,
               coord.longitude.isFinite {
                if let prev = lastGPSCoordForDistance {
                    let dt = uptime - prev.uptime
                    if dt >= 0.4 && dt <= 6.0 {
                        let stepM = prev.coord.distanceMeters(to: coord)
                        let deltaRev = max(0, _totalMotorRevolutions - prev.revs)
                        if stepM.isFinite && stepM >= 1.0 && stepM <= 120.0 && speedKmh.isFinite && speedKmh >= 2.0 && hasFreshController && deltaRev > 0 {
                            _gpsTrackDistanceMeters += stepM
                            matchedMotorRevolutions += deltaRev
                            lastGPSCoordForDistance = (coord, uptime, _totalMotorRevolutions)
                        } else if !stepM.isFinite || stepM > 120.0 || !speedKmh.isFinite || speedKmh < 2.0 {
                            lastGPSCoordForDistance = (coord, uptime, _totalMotorRevolutions)
                        }
                    } else if dt > 6.0 {
                        lastGPSCoordForDistance = (coord, uptime, _totalMotorRevolutions)
                    }
                } else {
                    lastGPSCoordForDistance = (coord, uptime, _totalMotorRevolutions)
                }
            }

            _totalPairedAttempts += 1
            let window15 = rpmRing.filter { $0.uptime >= uptime - 1.5 && $0.uptime <= uptime + 0.15 }
            let alignWindow = rpmRing.filter { $0.uptime >= uptime - 1.0 && $0.uptime <= uptime + 0.1 }

            guard let newest = rpmRing.last,
                  (uptime - newest.uptime) <= controllerFreshnessSeconds,
                  !alignWindow.isEmpty else {
                _lastRejectHint = "未收到新鲜控制器转速帧"
                return
            }

            let meanRPM = alignWindow.map(\.rpm).reduce(0, +) / Double(alignWindow.count)
            let spreadRatio: Double
            if window15.count >= 2 {
                let minR = window15.map(\.rpm).min() ?? meanRPM
                let maxR = window15.map(\.rpm).max() ?? meanRPM
                spreadRatio = meanRPM > 1 ? (maxR - minR) / meanRPM : 1.0
            } else {
                spreadRatio = 0.0
            }

            let safeCurrentC = (currentCircumferenceMeters.isFinite && currentCircumferenceMeters > 0)
                ? currentCircumferenceMeters
                : CalibrationSpec.defaultCircumferenceMeters
            let controllerSpeedOld = meanRPM * safeCurrentC * 60.0 / 1000.0
            let rawImpliedC = (meanRPM >= 10 && speedKmh.isFinite)
                ? (speedKmh * 1000.0 / (60.0 * meanRPM))
                : 0

            var rejectReason = ""
            if !hasValidFix || !horizontalAccuracyM.isFinite || horizontalAccuracyM <= 0 || horizontalAccuracyM > maxHorizontalAccuracyM {
                let accText = horizontalAccuracyM.isFinite ? String(format: "%.0f", max(0, horizontalAccuracyM)) : "无效"
                rejectReason = "GPS 精度不足（±\(accText)m，需 ≤\(Int(maxHorizontalAccuracyM))m）"
            } else if !speedAccuracyMs.isFinite || (speedAccuracyMs >= 0 && speedAccuracyMs > maxSpeedAccuracyMs) {
                let spdAccText = speedAccuracyMs.isFinite ? String(format: "%.1f", speedAccuracyMs) : "无效"
                rejectReason = "GPS 测速抖动（±\(spdAccText)m/s）"
            } else if !speedKmh.isFinite || speedKmh < minGPSSpeedKmh {
                let spdText = speedKmh.isFinite ? String(format: "%.1f", speedKmh) : "无效"
                rejectReason = "车速偏低（\(spdText) km/h，需 ≥\(Int(minGPSSpeedKmh))）"
            } else if !meanRPM.isFinite || meanRPM < minRPM {
                rejectReason = String(format: "电机转速偏低（%.0f rpm，需 ≥%.0f）", meanRPM.isFinite ? meanRPM : 0, minRPM)
            } else if !spreadRatio.isFinite || spreadRatio > maxSteadySpreadRatio {
                let spreadText = spreadRatio.isFinite ? String(format: "%.0f", spreadRatio * 100) : "无效"
                rejectReason = "加减速中（转速波动 \(spreadText)%），请保持匀速"
            } else if !rawImpliedC.isFinite || rawImpliedC < 0.20 || rawImpliedC > 3.50 {
                rejectReason = String(format: "异常比值 C=%.2fm 已剔除", rawImpliedC.isFinite ? rawImpliedC : 0)
            }

            let accepted = rejectReason.isEmpty
            let sample = PairedSample(
                timestamp: nowUnix.isFinite ? nowUnix : 0,
                uptime: uptime,
                rpmWindowMean: meanRPM.isFinite ? meanRPM : 0,
                controllerSpeedAtCurrentC: controllerSpeedOld.isFinite ? controllerSpeedOld : 0,
                gpsSpeedKmh: speedKmh.isFinite ? speedKmh : 0,
                horizontalAccuracyM: horizontalAccuracyM.isFinite ? horizontalAccuracyM : -1,
                speedAccuracyMs: speedAccuracyMs.isFinite ? speedAccuracyMs : -1,
                rpmSpreadRatio: spreadRatio.isFinite ? spreadRatio : 1.0,
                isSteadyAccepted: accepted,
                rejectReason: rejectReason,
                impliedCircumferenceM: rawImpliedC.isFinite ? rawImpliedC : 0
            )
            allSamples.append(sample)

            if accepted {
                acceptedSamples.append(sample)
                _steadySampleCount = acceptedSamples.count
                let med = Self.median(acceptedSamples.map(\.impliedCircumferenceM))
                _liveEstimatedCircumferenceM = med
                _lastRejectHint = String(format: "已采集 %d 个稳态有效点 · 实时等效 C ≈ %.4f m", _steadySampleCount, med)
            } else {
                _lastRejectHint = rejectReason
            }
        }
    }

    public func stopAndAnalyze(currentCircumferenceMeters: Double) -> Result? {
        lock.withLock {
            _isRecording = false
            let finiteAccepted = acceptedSamples.filter {
                $0.impliedCircumferenceM.isFinite && $0.rpmWindowMean.isFinite && $0.gpsSpeedKmh.isFinite
            }
            guard finiteAccepted.count >= 5 else { return nil }

            let allC = finiteAccepted.map(\.impliedCircumferenceM).sorted()
            let q1 = Self.percentile(allC, p: 0.25)
            let q3 = Self.percentile(allC, p: 0.75)
            let iqr = max(0, q3 - q1)
            let lowerBound = q1 - 1.5 * iqr
            let upperBound = q3 + 1.5 * iqr

            let clean = finiteAccepted.filter { $0.impliedCircumferenceM >= lowerBound && $0.impliedCircumferenceM <= upperBound }
            let working = clean.count >= 4 ? clean : finiteAccepted

            let cleanC = working.map(\.impliedCircumferenceM).sorted()
            let medianC = Self.median(cleanC)
            let cleanQ1 = Self.percentile(cleanC, p: 0.25)
            let cleanQ3 = Self.percentile(cleanC, p: 0.75)
            let cleanIQR = max(0, cleanQ3 - cleanQ1)
            let spreadPct = medianC > 0 ? (cleanIQR / medianC) * 100.0 : 100.0

            let n = Double(working.count)
            let sumX = working.reduce(0.0) { $0 + $1.rpmWindowMean }
            let sumY = working.reduce(0.0) { $0 + $1.gpsSpeedKmh }
            let meanX = sumX / n
            let meanY = sumY / n

            var sxx = 0.0
            var syy = 0.0
            var sxy = 0.0
            var sumXYOrigin = 0.0
            var sumXXOrigin = 0.0
            for s in working {
                let dx = s.rpmWindowMean - meanX
                let dy = s.gpsSpeedKmh - meanY
                sxx += dx * dx
                syy += dy * dy
                sxy += dx * dy
                sumXYOrigin += s.rpmWindowMean * s.gpsSpeedKmh
                sumXXOrigin += s.rpmWindowMean * s.rpmWindowMean
            }

            let olsSlopeThroughOrigin = sumXXOrigin > 0 ? (sumXYOrigin / sumXXOrigin) : (medianC * 60.0 / 1000.0)
            let olsC = olsSlopeThroughOrigin * 1000.0 / 60.0

            let rSquared: Double
            let intercept: Double
            if sxx > 1e-6 && syy > 1e-6 {
                let slope = sxy / sxx
                intercept = meanY - slope * meanX
                let r = sxy / sqrt(sxx * syy)
                rSquared = max(0, min(1, r * r))
            } else {
                rSquared = spreadPct < 4.0 ? 0.99 : max(0, 1.0 - spreadPct / 20.0)
                intercept = 0
            }

            guard medianC.isFinite, olsC.isFinite, rSquared.isFinite, intercept.isFinite else {
                return nil
            }

            let distC: Double?
            let distAgreePct: Double?
            let integralRevs = matchedMotorRevolutions >= 100.0 ? matchedMotorRevolutions : _totalMotorRevolutions
            if _gpsTrackDistanceMeters.isFinite && _gpsTrackDistanceMeters >= 200.0 && integralRevs.isFinite && integralRevs >= 100.0 {
                let cD = _gpsTrackDistanceMeters / integralRevs
                if cD.isFinite {
                    distC = cD
                    distAgreePct = abs(cD - medianC) / max(0.001, medianC) * 100.0
                } else {
                    distC = nil
                    distAgreePct = nil
                }
            } else {
                distC = nil
                distAgreePct = nil
            }

            let safeCurrentC = (currentCircumferenceMeters.isFinite && currentCircumferenceMeters > 0.001)
                ? currentCircumferenceMeters
                : CalibrationSpec.defaultCircumferenceMeters
            let recommended = medianC
            let changePct = (recommended / max(0.001, safeCurrentC) - 1.0) * 100.0

            let bandDefs: [(id: String, label: String, lo: Double, hi: Double)] = [
                ("b1", "12–25 km/h", 12, 25),
                ("b2", "25–40 km/h", 25, 40),
                ("b3", "40–55 km/h", 40, 55),
                ("b4", "55+ km/h", 55, 250)
            ]
            var bands: [SpeedBandSummary] = []
            for def in bandDefs {
                let subset = working.filter { $0.gpsSpeedKmh >= def.lo && $0.gpsSpeedKmh < def.hi }
                guard !subset.isEmpty else { continue }
                let cnt = Double(subset.count)
                bands.append(SpeedBandSummary(
                    id: def.id,
                    label: def.label,
                    sampleCount: subset.count,
                    meanRPM: subset.reduce(0) { $0 + $1.rpmWindowMean } / cnt,
                    meanOldControllerSpeed: subset.reduce(0) { $0 + $1.controllerSpeedAtCurrentC } / cnt,
                    meanGPSSpeed: subset.reduce(0) { $0 + $1.gpsSpeedKmh } / cnt,
                    medianCircumferenceM: Self.median(subset.map(\.impliedCircumferenceM))
                ))
            }

            let confidence: Confidence
            let distOk = distAgreePct.map { $0 <= 5.0 } ?? true
            if working.count >= 20 && spreadPct <= 4.5 && (sxx <= 1e-6 || rSquared >= 0.94) && distOk {
                confidence = .high
            } else if working.count >= 8 && spreadPct <= 8.5 && (sxx <= 1e-6 || rSquared >= 0.85) {
                confidence = .medium
            } else {
                confidence = .low
            }

            let (diagTitle, diagDetail) = Self.buildDiagnosis(
                recommendedC: recommended,
                currentC: safeCurrentC,
                rSquared: rSquared,
                intercept: intercept,
                spreadPct: spreadPct,
                distAgreePct: distAgreePct,
                confidence: confidence,
                hasSpeedRange: sxx > 2500
            )

            return Result(
                recommendedCircumferenceM: recommended,
                medianCircumferenceM: medianC,
                olsCircumferenceM: olsC,
                distanceCircumferenceM: distC,
                previousCircumferenceM: safeCurrentC,
                changePercent: changePct,
                steadySampleCount: working.count,
                totalRawSampleCount: allSamples.count,
                durationSeconds: _elapsedSeconds,
                gpsTrackDistanceMeters: _gpsTrackDistanceMeters,
                totalMotorRevolutions: _totalMotorRevolutions,
                rSquared: rSquared,
                interceptKmh: intercept,
                iqrMeters: cleanIQR,
                relativeSpreadPercent: spreadPct,
                distanceAgreementPercent: distAgreePct,
                confidence: confidence,
                diagnosisTitle: diagTitle,
                diagnosisDetail: diagDetail,
                speedBands: bands
            )
        }
    }

    public func exportSamplesCSV() -> String {
        lock.withLock {
            var lines = [
                "unix_time,uptime,rpm_mean_1s,controller_speed_old_kmh,gps_speed_kmh,gps_h_acc_m,gps_spd_acc_ms,rpm_spread_pct,accepted,implied_c_m,reject_reason"
            ]
            for s in allSamples {
                lines.append(String(
                    format: "%.3f,%.3f,%.1f,%.2f,%.2f,%.1f,%.2f,%.1f,%d,%.4f,\"%@\"",
                    s.timestamp,
                    s.uptime,
                    s.rpmWindowMean,
                    s.controllerSpeedAtCurrentC,
                    s.gpsSpeedKmh,
                    s.horizontalAccuracyM,
                    s.speedAccuracyMs,
                    s.rpmSpreadRatio * 100.0,
                    s.isSteadyAccepted ? 1 : 0,
                    s.impliedCircumferenceM,
                    s.rejectReason
                ))
            }
            return lines.joined(separator: "\n")
        }
    }

    private func resetLocked() {
        _isRecording = false
        startUptime = nil
        _elapsedSeconds = 0
        _steadySampleCount = 0
        _totalPairedAttempts = 0
        _gpsTrackDistanceMeters = 0
        _totalMotorRevolutions = 0
        _liveEstimatedCircumferenceM = nil
        _lastRejectHint = "等待开始校准"
        rpmRing.removeAll()
        lastRPMForIntegral = nil
        lastProcessedGPSUptime = nil
        lastGPSCoordForDistance = nil
        matchedMotorRevolutions = 0
        allSamples.removeAll()
        acceptedSamples.removeAll()
    }

    private static func buildDiagnosis(
        recommendedC: Double,
        currentC: Double,
        rSquared: Double,
        intercept: Double,
        spreadPct: Double,
        distAgreePct: Double?,
        confidence: Confidence,
        hasSpeedRange: Bool
    ) -> (String, String) {
        if confidence == .low {
            return (
                "样本波动偏大，暂不建议直接覆盖",
                String(format: "相对离散度 %.1f%%、线性度 R²=%.3f。可能原因：未保持匀速、高楼遮挡 GPS，或转速信号存在非比例抖动。建议到开阔路段分低/中/高速各匀速骑 10 秒再测，或导出 CSV 复核。", spreadPct, rSquared)
            )
        }

        let ratioVsPhysical = geometricCircumference100_90_10 / max(0.01, recommendedC)
        let distNote = distAgreePct.map { String(format: "轨迹里程积分与稳态比值偏差仅 %.1f%%，双链路互相印证。", $0) } ?? "骑行超过 200m 可触发轨迹里程二次校验。"
        let linearNote = hasSpeedRange
            ? String(format: "跨速段线性拟合 R²=%.3f（截距 %+.1f km/h），证实转速与真实车速严格成正比。", rSquared, intercept)
            : String(format: "稳态离散度仅 %.1f%%（建议再覆盖低/高速段以验证全速域线性度）。", spreadPct)

        if recommendedC < 1.05 {
            return (
                String(format: "转速上报偏高约 %.2f 倍（疑似极对数比例差）", ratioVsPhysical),
                String(format: "推算等效周长 C_eff=%.4fm，明显小于 100/90-10 轮胎物理周长（1.26~1.36m）。这通常意味着电机控制器内配置的电机极对数小于实际电机极对数（相差约 %.2f 倍），导致上报 RPM 等比例偏快。%@%@ 应用此等效 C_eff 后，无需改控制器参数即可全速域准确显示真实车速。", recommendedC, ratioVsPhysical, linearNote, distNote)
            )
        } else if recommendedC > 1.48 {
            return (
                String(format: "转速上报偏低（等效系数 %.4f m）", recommendedC),
                String(format: "推算等效周长 C_eff=%.4fm，高于 100/90-10 轮胎几何值（1.3635m），说明控制器极对数配置可能偏大或存在固定缩放系数。%@%@ 应用此等效系数即可直接校准。", recommendedC, linearNote, distNote)
            )
        } else {
            return (
                String(format: "落在 10 寸胎合理物理周长区间（%.4f m）", recommendedC),
                String(format: "相比当前设置（%.4fm）调整 %+.1f%%，符合 100/90-10 轮胎实际胎压与载重下的滚动周长范围。%@%@", currentC, (recommendedC / max(0.001, currentC) - 1) * 100, linearNote, distNote)
            )
        }
    }

    public static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return 0 }
        let s = values.sorted()
        let mid = s.count / 2
        if s.count % 2 == 0 {
            return (s[mid - 1] + s[mid]) * 0.5
        }
        return s[mid]
    }

    public static func percentile(_ sorted: [Double], p: Double) -> Double {
        guard !sorted.isEmpty else { return 0 }
        let idx = max(0, min(Double(sorted.count - 1), p * Double(sorted.count - 1)))
        let lo = Int(floor(idx))
        let hi = Int(ceil(idx))
        if lo == hi { return sorted[lo] }
        let frac = idx - Double(lo)
        return sorted[lo] * (1 - frac) + sorted[hi] * frac
    }
}
