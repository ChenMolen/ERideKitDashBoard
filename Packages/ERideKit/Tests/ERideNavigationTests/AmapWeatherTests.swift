import ERideDomain
import Foundation
import XCTest
@testable import ERideNavigation

final class AmapWeatherTests: XCTestCase {
    func testAmapWeatherParsersAndRainAlertEvaluation() {
        let regeoJSON = Data(#"{"status":"1","regeocode":{"addressComponent":{"adcode":"110105"}}}"#.utf8)
        XCTAssertEqual(AmapWeather.parseRegeoAdcode(regeoJSON), "110105")

        let invalidRegeoJSON = Data(#"{"status":"1","regeocode":{"addressComponent":{"adcode":[]}}}"#.utf8)
        XCTAssertEqual(AmapWeather.parseRegeoAdcode(invalidRegeoJSON), "")

        let liveJSON = Data(#"{"status":"1","lives":[{"weather":"小雨","temperature":"19"}]}"#.utf8)
        let live = AmapWeather.parseLive(liveJSON)
        XCTAssertEqual(live?.weather, "小雨")
        XCTAssertEqual(live?.temperatureC, 19.0)

        let badTempJSON = Data(#"{"status":"1","lives":[{"weather":"晴","temperature":"999"}]}"#.utf8)
        let badTempLive = AmapWeather.parseLive(badTempJSON)
        XCTAssertEqual(badTempLive?.weather, "晴")
        XCTAssertNil(badTempLive?.temperatureC)

        let castJSON = Data(#"{"status":"1","forecasts":[{"casts":[{"date":"2026-12-04","dayweather":"阴","nightweather":"阵雨"}]}]}"#.utf8)
        let today = AmapWeather.parseTodayCast(castJSON)
        XCTAssertEqual(today?.dayWeather, "阴")
        XCTAssertEqual(today?.nightWeather, "阵雨")

        let nowAlert = AmapWeather.evaluate(live: live, today: today, localHour: 10)
        XCTAssertEqual(nowAlert.0, .rainingNow)
        XCTAssertTrue(nowAlert.1.contains("小雨"))

        let sunnyLive = AmapWeather.Live(weather: "多云", temperatureC: 22)
        let nightAlert = AmapWeather.evaluate(live: sunnyLive, today: today, localHour: 14)
        XCTAssertEqual(nightAlert.0, .rainLater)
        XCTAssertTrue(nightAlert.1.contains("今晚有阵雨"))

        let dayOnlyRain = AmapWeather.DayCast(date: "2026-12-04", dayWeather: "小雨", nightWeather: "晴")
        let eveningClear = AmapWeather.evaluate(live: sunnyLive, today: dayOnlyRain, localHour: 19)
        XCTAssertEqual(eveningClear.0, .none)
        XCTAssertEqual(eveningClear.1, "")
    }

    func testAmapWeatherServiceCachesAdcodeAndRefreshesOnMoveWithSecretStore() async throws {
        let regeoCalls = LockedCounter()
        let weatherCalls = LockedCounter()
        let clock = LockedBox<TimeInterval>(500.0)
        let logger = MockRideLogger()
        let secrets = MockSecretStore()
        try secrets.saveGlobalString("weather_secret_key", scope: AmapWebServiceClient.defaultCredentialScope, key: AmapWebServiceClient.defaultCredentialKey)

        let service = AmapWeatherService(
            fetch: { path, params in
                if path == "/v3/geocode/regeo" {
                    _ = regeoCalls.increment()
                    return Data(#"{"status":"1","regeocode":{"addressComponent":{"adcode":"310101"}}}"#.utf8)
                }
                _ = weatherCalls.increment()
                let isForecast = params.contains { $0.0 == "extensions" && $0.1 == "all" }
                if isForecast {
                    return Data(#"{"status":"1","forecasts":[{"casts":[{"date":"2026-12-04","dayweather":"多云","nightweather":"小雨"}]}]}"#.utf8)
                } else {
                    return Data(#"{"status":"1","lives":[{"weather":"多云","temperature":"21"}]}"#.utf8)
                }
            },
            logger: logger,
            secretStore: secrets,
            uptimeClock: { clock.value },
            localHour: { 15 }
        )

        let p1 = NavigationGeoPoint(latitude: 31.2304, longitude: 121.4737)
        XCTAssertTrue(service.needsRefresh(key: nil, gcj02: p1, uptimeSec: 500))
        service.markAttempt(key: nil, uptimeSec: 500)
        // While in flight, duplicate needsRefresh returns false.
        XCTAssertFalse(service.needsRefresh(key: nil, gcj02: p1, uptimeSec: 501))

        await service.refresh(key: nil, gcj02: p1)
        XCTAssertEqual(regeoCalls.value, 1)
        XCTAssertEqual(weatherCalls.value, 2)
        XCTAssertEqual(service.current.alertLevel, .rainLater)
        XCTAssertEqual(service.current.temperatureC, 21.0)
        XCTAssertEqual(service.current.alertSinceUptime, 500.0)
        XCTAssertTrue(logger.registeredSecrets.contains("weather_secret_key"))
        XCTAssertFalse(service.needsRefresh(key: nil, gcj02: p1, uptimeSec: 560))

        // Same alert level & text preserves alertSinceUptime.
        clock.value = 1500.0
        service.markAttempt(key: nil, uptimeSec: 1500)
        await service.refresh(key: nil, gcj02: p1)
        XCTAssertEqual(regeoCalls.value, 1, "adcode should remain cached for same location")
        XCTAssertEqual(service.current.alertSinceUptime, 500.0)

        // Moving > 3km invalidates adcode after retry window.
        let p2 = NavigationGeoPoint(latitude: 31.2804, longitude: 121.4737)
        XCTAssertTrue(service.needsRefresh(key: nil, gcj02: p2, uptimeSec: 1650))

        service.clear()
        XCTAssertEqual(service.current.alertLevel, .none)
        XCTAssertEqual(service.current.conditionText, "")
    }

    func testDirectRefreshWithoutMarkAttemptGuardsInFlightAndUpdatesCooldown() async throws {
        let clock = LockedBox<TimeInterval>(100.0)
        let fetchStarted = LockedBox<Bool>(false)
        let p1 = NavigationGeoPoint(latitude: 31.2304, longitude: 121.4737)

        let service = AmapWeatherService(
            fetch: { path, _ in
                fetchStarted.value = true
                try? await Task.sleep(nanoseconds: 80_000_000)
                if path == "/v3/geocode/regeo" {
                    return Data(#"{"status":"1","regeocode":{"addressComponent":{"adcode":"310101"}}}"#.utf8)
                }
                return Data(#"{"status":"1","lives":[{"weather":"晴","temperature":"22"}]}"#.utf8)
            },
            uptimeClock: { clock.value },
            localHour: { 12 }
        )

        XCTAssertTrue(service.needsRefresh(key: "direct_key", gcj02: p1, uptimeSec: 100))
        let task = Task {
            await service.refresh(key: "direct_key", gcj02: p1)
        }
        while !fetchStarted.value {
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        // Even without calling markAttempt, inFlight must suppress concurrent needsRefresh.
        XCTAssertFalse(service.needsRefresh(key: "direct_key", gcj02: p1, uptimeSec: 101))

        await task.value
        XCTAssertEqual(service.current.conditionText, "晴")
        // Cooldown applies immediately after direct refresh, and resets after refreshIntervalSec.
        XCTAssertFalse(service.needsRefresh(key: "direct_key", gcj02: p1, uptimeSec: 120))
        XCTAssertTrue(service.needsRefresh(key: "direct_key", gcj02: p1, uptimeSec: 100 + AmapWeather.refreshIntervalSec + 1))
    }
}
