import CoreLocation
import CoreMotion
import ERideDomain
import Foundation

/// GPS + 50Hz 六轴惯导采集器（CoreLocation + CoreMotion）。
/// 职责：
/// - 在未连接硬件车速源或断流时，作为明确标注的「手机 GPS」测速源
/// - 持续提供海拔、航向角、定位坐标（供骑行导航使用）
/// - 持续提供 50Hz 纵向加减速 G 值与压弯倾角（支持一键零点校准）
final class LocationMotionProvider: NSObject, CLLocationManagerDelegate, @unchecked Sendable {
    struct GPSReading: Equatable, Sendable {
        var speedKmh: Double = 0
        var speedAccuracy: Double = -1
        var altitudeMeters: Double = 0
        var headingDegrees: Double = 0
        var horizontalAccuracy: Double = -1
        var hasValidFix: Bool = false
        var coordinate: NavigationGeoPoint?
        var uptime: TimeInterval = 0
    }

    struct MotionReading: Equatable, Sendable {
        var longitudinalG: Double = 0
        var lateralG: Double = 0
        var leanAngleDeg: Double = 0
        var uptime: TimeInterval = 0
    }

    private let lock = NSLock()
    private var _onGPSUpdate: (@Sendable (GPSReading) -> Void)?
    private var _onMotionUpdate: (@Sendable (MotionReading) -> Void)?
    private var _onLog: (@Sendable (String) -> Void)?

    var onGPSUpdate: (@Sendable (GPSReading) -> Void)? {
        get { lock.withLock { _onGPSUpdate } }
        set { lock.withLock { _onGPSUpdate = newValue } }
    }

    var onMotionUpdate: (@Sendable (MotionReading) -> Void)? {
        get { lock.withLock { _onMotionUpdate } }
        set { lock.withLock { _onMotionUpdate = newValue } }
    }

    var onLog: (@Sendable (String) -> Void)? {
        get { lock.withLock { _onLog } }
        set { lock.withLock { _onLog = newValue } }
    }

    private let locationManager = CLLocationManager()
    private let motionManager = CMMotionManager()
    private let motionQueue = OperationQueue()

    private var running = false
    private var lastGPS = GPSReading()
    private var lastMotion = MotionReading()
    private var zeroPitchRad: Double = 0
    private var zeroRollRad: Double = 0
    private var smoothedLongG: Double = 0
    private var smoothedLatG: Double = 0
    private var smoothedLeanDeg: Double = 0
    private var lastMotionPublish: TimeInterval = 0
    private var lastHeadingPublish: TimeInterval = 0

    override init() {
        super.init()
        motionQueue.name = "com.eridekit.dashboard.motion"
        motionQueue.maxConcurrentOperationCount = 1
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.activityType = .otherNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.headingFilter = 3.0
        locationManager.pausesLocationUpdatesAutomatically = false
    }

    func start() {
        let shouldStart = lock.withLock { () -> Bool in
            guard !running else { return false }
            running = true
            return true
        }
        guard shouldStart else { return }

        let status = locationManager.authorizationStatus
        if status == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        } else if status == .authorizedWhenInUse || status == .authorizedAlways {
            enableLocationUpdates()
        }

        startMotionUpdates()
    }

    func requestAlwaysPermission() {
        locationManager.requestAlwaysAuthorization()
    }

    func stop() {
        let shouldStop = lock.withLock { () -> Bool in
            guard running else { return false }
            running = false
            return true
        }
        guard shouldStop else { return }
        locationManager.stopUpdatingLocation()
        locationManager.stopUpdatingHeading()
        motionManager.stopDeviceMotionUpdates()
    }

    /// 手机固定在车把/口袋后，以当前姿态设为倾角零点
    func calibrateIMUZero() {
        if let attitude = motionManager.deviceMotion?.attitude {
            let logCb = lock.withLock { () -> (@Sendable (String) -> Void)? in
                zeroPitchRad = attitude.pitch
                zeroRollRad = attitude.roll
                return _onLog
            }
            logCb?("惯导姿态零点已校准")
        }
    }

    /// Combines the latest GPS + IMU state into a vendor-neutral `.phoneSensor` `TelemetryObservation`.
    func currentObservation(nowUptime: TimeInterval = ProcessInfo.processInfo.systemUptime) -> TelemetryObservation {
        let (gps, motion) = lock.withLock { (lastGPS, lastMotion) }
        let gpsFresh = gps.uptime > 0 && (nowUptime - gps.uptime) <= 6.0
        let motionFresh = motion.uptime > 0 && (nowUptime - motion.uptime) <= 1.5

        return TelemetryObservation(
            origin: TelemetryOrigin(domain: .phoneSensor, pluginID: "platform.phone_sensor", displayLabel: "手机 GPS"),
            observedUptime: max(gps.uptime, motion.uptime) > 0 ? max(gps.uptime, motion.uptime) : nowUptime,
            speedKmh: (gpsFresh && gps.hasValidFix) ? gps.speedKmh : nil,
            altitudeMeters: gpsFresh ? gps.altitudeMeters : nil,
            headingDegrees: gpsFresh ? gps.headingDegrees : nil,
            gpsAccuracyMeters: gpsFresh ? gps.horizontalAccuracy : nil,
            hasGPSFix: gpsFresh && gps.hasValidFix,
            latitudeWGS84: gpsFresh ? gps.coordinate?.latitude : nil,
            longitudeWGS84: gpsFresh ? gps.coordinate?.longitude : nil,
            leanAngleDeg: motionFresh ? motion.leanAngleDeg : nil,
            longitudinalG: motionFresh ? motion.longitudinalG : nil,
            lateralG: motionFresh ? motion.lateralG : nil,
            powerEvidence: PowerEvidence(
                origin: TelemetryOrigin(domain: .phoneSensor, pluginID: "platform.phone_sensor", displayLabel: "手机 GPS"),
                state: .unknown,
                tier: .ineligible,
                observedUptime: nowUptime,
                reason: "手机传感不触发自动开机"
            )
        )
    }

    private func enableLocationUpdates() {
        #if !targetEnvironment(simulator)
        if Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") is [String] {
            locationManager.allowsBackgroundLocationUpdates = true
        }
        #endif
        locationManager.showsBackgroundLocationIndicator = true
        locationManager.startUpdatingLocation()
        if CLLocationManager.headingAvailable() {
            locationManager.startUpdatingHeading()
        }
    }

    private func startMotionUpdates() {
        guard motionManager.isDeviceMotionAvailable else { return }
        motionManager.deviceMotionUpdateInterval = 1.0 / 50.0
        motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: motionQueue) { [weak self] motion, _ in
            guard let self, let motion else { return }
            let now = ProcessInfo.processInfo.systemUptime
            let rawLongG = -(motion.userAcceleration.z * 0.75 + motion.userAcceleration.y * 0.65)
            let rawLatG = motion.userAcceleration.x

            let publishedReading: (MotionReading, (@Sendable (MotionReading) -> Void)?)? = self.lock.withLock {
                let leanDeg = (motion.attitude.roll - self.zeroRollRad) * 180.0 / .pi
                self.smoothedLongG += (max(-1.2, min(1.2, rawLongG)) - self.smoothedLongG) * 0.15
                self.smoothedLatG += (max(-1.2, min(1.2, rawLatG)) - self.smoothedLatG) * 0.15
                self.smoothedLeanDeg += (max(-55, min(55, leanDeg)) - self.smoothedLeanDeg) * 0.18

                let reading = MotionReading(
                    longitudinalG: self.smoothedLongG,
                    lateralG: self.smoothedLatG,
                    leanAngleDeg: self.smoothedLeanDeg,
                    uptime: now
                )
                self.lastMotion = reading

                guard now - self.lastMotionPublish >= 0.04 else { return nil }
                self.lastMotionPublish = now
                return (reading, self._onMotionUpdate)
            }

            if let (reading, cb) = publishedReading {
                cb?(reading)
            }
        }
    }

    // MARK: - CLLocationManagerDelegate

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        let isRunning = lock.withLock { running }
        let logCb = lock.withLock { _onLog }
        if isRunning && (status == .authorizedWhenInUse || status == .authorizedAlways) {
            enableLocationUpdates()
            logCb?("定位权限已就绪（\(status == .authorizedAlways ? "始终允许" : "使用时允许")）")
        } else if status == .denied || status == .restricted {
            logCb?("定位权限未开启：将仅依赖车载蓝牙测速")
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let loc = locations.last else { return }
        guard abs(loc.timestamp.timeIntervalSinceNow) <= 5.0 else { return }
        let validAccuracy = loc.horizontalAccuracy >= 0 && loc.horizontalAccuracy <= 80
        let rawSpeedKmh = loc.speed >= 0 ? loc.speed * 3.6 : 0
        let cleanSpeed = (rawSpeedKmh < 1.8 && loc.horizontalAccuracy > 15) ? 0 : rawSpeedKmh
        let now = ProcessInfo.processInfo.systemUptime

        let (reading, cb) = lock.withLock { () -> (GPSReading, (@Sendable (GPSReading) -> Void)?) in
            lastGPS.speedKmh = validAccuracy ? cleanSpeed : 0
            lastGPS.speedAccuracy = loc.speedAccuracy
            lastGPS.altitudeMeters = loc.verticalAccuracy >= 0 ? loc.altitude : lastGPS.altitudeMeters
            if loc.course >= 0 && rawSpeedKmh > 3.0 {
                lastGPS.headingDegrees = loc.course
            }
            lastGPS.horizontalAccuracy = loc.horizontalAccuracy
            lastGPS.hasValidFix = validAccuracy
            lastGPS.coordinate = NavigationGeoPoint(latitude: loc.coordinate.latitude, longitude: loc.coordinate.longitude)
            lastGPS.uptime = now
            return (lastGPS, _onGPSUpdate)
        }

        DispatchQueue.main.async {
            cb?(reading)
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard newHeading.headingAccuracy >= 0 else { return }
        let heading = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        let now = ProcessInfo.processInfo.systemUptime

        let published: (GPSReading, (@Sendable (GPSReading) -> Void)?)? = lock.withLock {
            lastGPS.headingDegrees = heading
            guard now - lastHeadingPublish >= 0.25 else { return nil }
            lastHeadingPublish = now
            return (lastGPS, _onGPSUpdate)
        }

        if let (reading, cb) = published {
            DispatchQueue.main.async {
                cb?(reading)
            }
        }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        if let clError = error as? CLError, clError.code == .locationUnknown { return }
        let logCb = lock.withLock { _onLog }
        logCb?("定位采集异常：\(error.localizedDescription)")
    }
}
