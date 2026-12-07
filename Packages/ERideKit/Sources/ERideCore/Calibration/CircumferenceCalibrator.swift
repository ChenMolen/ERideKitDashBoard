import Foundation
import ERideDomain

/// Known-distance rolling circumference calibrator using trapezoidal RPM integration.
public final class CircumferenceCalibrator: @unchecked Sendable {
    public static let geometricCircumference100_90_10: Double = Double.pi * 0.434

    public struct Sample: Equatable, Sendable {
        public let uptime: TimeInterval
        public let rpm: Int

        public init(uptime: TimeInterval, rpm: Int) {
            self.uptime = uptime
            self.rpm = rpm
        }
    }

    public struct CalibrationResult: Equatable, Sendable {
        public let knownDistanceMeters: Double
        public let totalRevolutions: Double
        public let durationSeconds: TimeInterval
        public let sampleCount: Int
        public let computedCircumferenceMeters: Double
        public let diffVsGeometricPercent: Double

        public init(
            knownDistanceMeters: Double,
            totalRevolutions: Double,
            durationSeconds: TimeInterval,
            sampleCount: Int,
            computedCircumferenceMeters: Double,
            diffVsGeometricPercent: Double
        ) {
            self.knownDistanceMeters = knownDistanceMeters
            self.totalRevolutions = totalRevolutions
            self.durationSeconds = durationSeconds
            self.sampleCount = sampleCount
            self.computedCircumferenceMeters = computedCircumferenceMeters
            self.diffVsGeometricPercent = diffVsGeometricPercent
        }
    }

    private let lock = NSLock()
    private var _isRecording = false
    private var _sampleCount = 0
    private var _elapsedSeconds: TimeInterval = 0
    private var _accumulatedRevolutions: Double = 0
    private var _lastRPM: Int = 0
    private var samples: [Sample] = []

    public var isRecording: Bool { lock.withLock { _isRecording } }
    public var sampleCount: Int { lock.withLock { _sampleCount } }
    public var elapsedSeconds: TimeInterval { lock.withLock { _elapsedSeconds } }
    public var accumulatedRevolutions: Double { lock.withLock { _accumulatedRevolutions } }
    public var lastRPM: Int { lock.withLock { _lastRPM } }

    public init() {}

    public func startRecording() {
        lock.withLock {
            samples.removeAll()
            _sampleCount = 0
            _elapsedSeconds = 0
            _accumulatedRevolutions = 0
            _lastRPM = 0
            _isRecording = true
        }
    }

    public func recordControllerSample(rpm: Int, uptime: TimeInterval) {
        appendSample(rpm: rpm, uptime: uptime)
    }

    public func appendSample(rpm: Int, uptime: TimeInterval) {
        guard uptime.isFinite else { return }
        lock.withLock {
            guard _isRecording else { return }
            if let prev = samples.last {
                guard uptime > prev.uptime else { return }
                let dt = uptime - prev.uptime
                if dt < 5.0 {
                    let avgRpm = (Double(max(0, prev.rpm)) + Double(max(0, rpm))) * 0.5
                    _accumulatedRevolutions += (avgRpm / 60.0) * dt
                }
                if let first = samples.first {
                    _elapsedSeconds = max(0, uptime - first.uptime)
                }
            }
            samples.append(Sample(uptime: uptime, rpm: rpm))
            _sampleCount = samples.count
            _lastRPM = rpm
        }
    }

    public func stopRecording(knownDistanceMeters: Double) -> CalibrationResult? {
        lock.withLock {
            _isRecording = false
            guard knownDistanceMeters.isFinite,
                  knownDistanceMeters > 1.0,
                  samples.count >= 2,
                  _accumulatedRevolutions > 0.5 else {
                return nil
            }
            let duration = max(0, (samples.last?.uptime ?? 0) - (samples.first?.uptime ?? 0))
            let c = knownDistanceMeters / _accumulatedRevolutions
            let diff = (c / Self.geometricCircumference100_90_10 - 1.0) * 100.0
            return CalibrationResult(
                knownDistanceMeters: knownDistanceMeters,
                totalRevolutions: _accumulatedRevolutions,
                durationSeconds: duration,
                sampleCount: samples.count,
                computedCircumferenceMeters: c,
                diffVsGeometricPercent: diff
            )
        }
    }

    public func reset() {
        lock.withLock {
            _isRecording = false
            samples.removeAll()
            _sampleCount = 0
            _elapsedSeconds = 0
            _accumulatedRevolutions = 0
            _lastRPM = 0
        }
    }
}
