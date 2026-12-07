import ERideDomain
import Foundation

/// Amap weather parsers and precipitation alert evaluation rules.
public enum AmapWeather {
    public static let refreshIntervalSec: TimeInterval = 900.0
    public static let failureRetrySec: TimeInterval = 120.0
    public static let regeoMoveMeters: Double = 3000.0

    public struct Live: Equatable, Sendable {
        public let weather: String
        public let temperatureC: Double?

        public init(weather: String, temperatureC: Double?) {
            self.weather = weather
            self.temperatureC = temperatureC
        }
    }

    public struct DayCast: Equatable, Sendable {
        public let date: String
        public let dayWeather: String
        public let nightWeather: String

        public init(date: String, dayWeather: String, nightWeather: String) {
            self.date = date
            self.dayWeather = dayWeather
            self.nightWeather = nightWeather
        }
    }

    public static func normalizedKey(_ key: String) -> String {
        key.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func regeoParams(key: String, gcj02: NavigationGeoPoint) -> [(String, String)] {
        [
            ("key", normalizedKey(key)),
            ("location", String(format: "%.6f,%.6f", gcj02.longitude, gcj02.latitude)),
            ("extensions", "base")
        ]
    }

    public static func weatherParams(key: String, adcode: String, forecast: Bool) -> [(String, String)] {
        [
            ("key", normalizedKey(key)),
            ("city", adcode),
            ("extensions", forecast ? "all" : "base")
        ]
    }

    public static func parseRegeoAdcode(_ data: Data) -> String {
        guard let root = jsonObject(data), str(root["status"]) == "1",
              let regeo = root["regeocode"] as? [String: Any],
              let comp = regeo["addressComponent"] as? [String: Any] else {
            return ""
        }
        let adcode = str(comp["adcode"])
        return (adcode.count == 6 && adcode.allSatisfy { $0.isASCII && $0.isNumber }) ? adcode : ""
    }

    public static func parseLive(_ data: Data) -> Live? {
        guard let root = jsonObject(data), str(root["status"]) == "1",
              let lives = root["lives"] as? [Any],
              let first = lives.first as? [String: Any] else {
            return nil
        }
        let weather = str(first["weather"])
        guard !weather.isEmpty else { return nil }
        var temp: Double? = Double(str(first["temperature"]))
        if let t = temp, !(t.isFinite && t > -80.0 && t < 70.0) {
            temp = nil
        }
        return Live(weather: weather, temperatureC: temp)
    }

    public static func parseTodayCast(_ data: Data) -> DayCast? {
        guard let root = jsonObject(data), str(root["status"]) == "1",
              let forecasts = root["forecasts"] as? [Any],
              let fc = forecasts.first as? [String: Any],
              let casts = fc["casts"] as? [Any],
              let today = casts.first as? [String: Any] else {
            return nil
        }
        return DayCast(
            date: str(today["date"]),
            dayWeather: str(today["dayweather"]),
            nightWeather: str(today["nightweather"])
        )
    }

    public static func isWet(_ text: String) -> Bool {
        text.contains("雨") || text.contains("雪") || text.contains("冰雹")
    }

    public static func evaluate(live: Live?, today: DayCast?, localHour: Int) -> (WeatherAlertLevel, String) {
        if let l = live, isWet(l.weather) {
            return (.rainingNow, "正在下\(l.weather) · 注意路滑")
        }
        if let t = today {
            if localHour < 18 && isWet(t.dayWeather) {
                return (.rainLater, "今天白天有\(t.dayWeather) · 记得带雨具")
            }
            if isWet(t.nightWeather) {
                return (.rainLater, "今晚有\(t.nightWeather) · 记得带雨具")
            }
        }
        return (.none, "")
    }

    private static func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private static func str(_ raw: Any?) -> String {
        if let s = raw as? String {
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if let n = raw as? NSNumber {
            return n.stringValue
        }
        return ""
    }
}

/// Thread-safe weather refresher that caches district `adcode` and swallows transient network errors.
public final class AmapWeatherService: @unchecked Sendable {
    private let lock = NSLock()
    private let fetch: @Sendable (String, [(String, String)]) async throws -> Data
    private let logger: (any RideLoggerProtocol)?
    private let secretStore: (any SecretStoreProtocol)?
    private let credentialScope: String
    private let credentialKey: String
    private let uptimeClock: @Sendable () -> TimeInterval
    private let localHour: @Sendable () -> Int

    private var _current = WeatherReading()
    private var adcode: String = ""
    private var adcodePoint: NavigationGeoPoint?
    private var lastAttemptUptime: TimeInterval = -1e9
    private var lastAttemptFailed: Bool = false
    private var lastKey: String = ""
    private var inFlight: Bool = false
    private var attemptMarked: Bool = false

    public init(
        fetch: @escaping @Sendable (String, [(String, String)]) async throws -> Data,
        logger: (any RideLoggerProtocol)? = nil,
        secretStore: (any SecretStoreProtocol)? = nil,
        credentialScope: String = AmapWebServiceClient.defaultCredentialScope,
        credentialKey: String = AmapWebServiceClient.defaultCredentialKey,
        uptimeClock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        localHour: @escaping @Sendable () -> Int = { Calendar.current.component(.hour, from: Date()) }
    ) {
        self.fetch = fetch
        self.logger = logger
        self.secretStore = secretStore
        self.credentialScope = credentialScope
        self.credentialKey = credentialKey
        self.uptimeClock = uptimeClock
        self.localHour = localHour
    }

    public convenience init(
        client: AmapWebServiceClient,
        logger: (any RideLoggerProtocol)? = nil,
        secretStore: (any SecretStoreProtocol)? = nil,
        credentialScope: String = AmapWebServiceClient.defaultCredentialScope,
        credentialKey: String = AmapWebServiceClient.defaultCredentialKey,
        uptimeClock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        localHour: @escaping @Sendable () -> Int = { Calendar.current.component(.hour, from: Date()) }
    ) {
        self.init(
            fetch: { path, params in
                try await client.getRawData(path: path, params: params)
            },
            logger: logger,
            secretStore: secretStore,
            credentialScope: credentialScope,
            credentialKey: credentialKey,
            uptimeClock: uptimeClock,
            localHour: localHour
        )
    }

    public var current: WeatherReading {
        lock.withLock { _current }
    }

    public func resolveKey(_ explicitKey: String? = nil) -> String? {
        if let explicitKey {
            let trimmed = AmapWeather.normalizedKey(explicitKey)
            if !trimmed.isEmpty {
                logger?.registerSecret(trimmed)
                return trimmed
            }
        }
        guard let secretStore else { return nil }
        if case .loaded(let saved) = secretStore.loadGlobalString(scope: credentialScope, key: credentialKey) {
            let trimmed = AmapWeather.normalizedKey(saved)
            if !trimmed.isEmpty {
                logger?.registerSecret(trimmed)
                return trimmed
            }
        }
        return nil
    }

    public func needsRefresh(key: String? = nil, gcj02: NavigationGeoPoint?, uptimeSec: TimeInterval) -> Bool {
        guard let k = resolveKey(key), let here = gcj02 else { return false }
        return lock.withLock {
            if inFlight { return false }
            if k != lastKey { return true }
            guard !adcode.isEmpty, let anchor = adcodePoint else {
                return lastAttemptUptime < 0 || (uptimeSec - lastAttemptUptime) >= AmapWeather.failureRetrySec
            }
            let sinceLast = uptimeSec - lastAttemptUptime
            if anchor.distanceMeters(to: here) > AmapWeather.regeoMoveMeters {
                return sinceLast >= AmapWeather.failureRetrySec
            }
            let interval = lastAttemptFailed ? AmapWeather.failureRetrySec : AmapWeather.refreshIntervalSec
            return sinceLast >= interval
        }
    }

    public func markAttempt(key: String? = nil, uptimeSec: TimeInterval) {
        let k = resolveKey(key) ?? ""
        lock.withLock {
            inFlight = true
            attemptMarked = true
            lastAttemptUptime = uptimeSec
            if k != lastKey {
                lastKey = k
                adcode = ""
                adcodePoint = nil
            }
        }
    }

    public func refresh(key: String? = nil, gcj02: NavigationGeoPoint) async {
        let now = uptimeClock()
        lock.withLock {
            inFlight = true
            if !attemptMarked {
                lastAttemptUptime = now
            }
            attemptMarked = false
        }
        defer {
            lock.withLock {
                inFlight = false
                attemptMarked = false
            }
        }
        guard let resolvedKey = resolveKey(key) else {
            lock.withLock { lastAttemptFailed = true }
            return
        }
        lock.withLock {
            if resolvedKey != lastKey {
                lastKey = resolvedKey
                adcode = ""
                adcodePoint = nil
            }
        }
        do {
            let (cachedCode, anchor) = lock.withLock { (adcode, adcodePoint) }
            var code = cachedCode
            let needsRegeo = code.isEmpty || (anchor.map { $0.distanceMeters(to: gcj02) > AmapWeather.regeoMoveMeters } ?? true)
            if needsRegeo {
                let regeoData = try await fetch("/v3/geocode/regeo", AmapWeather.regeoParams(key: resolvedKey, gcj02: gcj02))
                code = AmapWeather.parseRegeoAdcode(regeoData)
                guard !code.isEmpty else {
                    lock.withLock { lastAttemptFailed = true }
                    return
                }
                lock.withLock {
                    adcode = code
                    adcodePoint = gcj02
                }
            }
            let liveData = try await fetch("/v3/weather/weatherInfo", AmapWeather.weatherParams(key: resolvedKey, adcode: code, forecast: false))
            let castData = try await fetch("/v3/weather/weatherInfo", AmapWeather.weatherParams(key: resolvedKey, adcode: code, forecast: true))
            let live = AmapWeather.parseLive(liveData)
            let today = AmapWeather.parseTodayCast(castData)
            guard live != nil || today != nil else {
                lock.withLock { lastAttemptFailed = true }
                return
            }
            apply(live: live, today: today)
            lock.withLock { lastAttemptFailed = false }
        } catch {
            lock.withLock { lastAttemptFailed = true }
        }
    }

    /// Applies updated weather state; resets `alertSinceUptime` only when alert level or text changes.
    public func apply(live: AmapWeather.Live?, today: AmapWeather.DayCast?) {
        let (level, text) = AmapWeather.evaluate(live: live, today: today, localHour: localHour())
        let now = uptimeClock()
        lock.withLock {
            let prev = _current
            let since = (level != prev.alertLevel || text != prev.alertText) ? now : prev.alertSinceUptime
            _current = WeatherReading(
                conditionText: live?.weather ?? prev.conditionText,
                temperatureC: live?.temperatureC ?? prev.temperatureC,
                alertLevel: level,
                alertText: text,
                alertSinceUptime: level == .none ? 0 : since
            )
        }
    }

    public func clear() {
        lock.withLock {
            _current = WeatherReading()
            adcode = ""
            adcodePoint = nil
            lastAttemptUptime = -1e9
            lastAttemptFailed = false
            lastKey = ""
            inFlight = false
            attemptMarked = false
        }
    }
}
