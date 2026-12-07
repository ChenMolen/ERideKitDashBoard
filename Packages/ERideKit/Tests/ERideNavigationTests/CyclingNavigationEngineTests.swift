import ERideDomain
import Foundation
import XCTest
@testable import ERideNavigation

@MainActor
final class CyclingNavigationEngineTests: XCTestCase {
    private static func makeTwoStepRouteJSON(step2Lon: Double = 113.9510, step2Lat: Double = 22.5365) -> Data {
        let str = """
        {
          "status":"1","info":"OK",
          "route":{
            "paths":[{
              "distance":"500",
              "cost":{"duration":"90"},
              "steps":[
                {"instruction":"向北直行200米","road_name":"一号路","action":"直行","step_distance":"200","cost":{"duration":"35"},"polyline":"113.9500,22.5340;113.9500,22.5355"},
                {"instruction":"左转到达终点","road_name":"二号路","action":"左转","step_distance":"300","cost":{"duration":"55"},"polyline":"113.9500,22.5355;\(step2Lon),\(step2Lat)"}
              ]
            }]
          }
        }
        """
        return Data(str.utf8)
    }

    func testNavigationProgressionArrivalAndRerouteGenerationInvalidation() async throws {
        let clock = LockedBox<TimeInterval>(100.0)
        let routeCalls = LockedCounter()
        let mapCalls = LockedCounter()
        let logger = MockRideLogger()
        let secrets = MockSecretStore()
        try secrets.saveGlobalString("nav_test_key", scope: AmapWebServiceClient.defaultCredentialScope, key: AmapWebServiceClient.defaultCredentialKey)

        let destinationGCJ = NavigationGeoPoint(latitude: 22.5365, longitude: 113.9510)
        let dest = NavigationPOI(id: "D1", name: "目的地公园", address: "二号路", location: destinationGCJ)

        let routePayload = Self.makeTwoStepRouteJSON()
        let client = AmapWebServiceClient(
            transport: { url in
                if url.path.contains("staticmap") {
                    _ = mapCalls.increment()
                    try? await Task.sleep(nanoseconds: 80_000_000)
                    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                    return (Data(repeating: 0, count: 16), resp)
                }
                _ = routeCalls.increment()
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (routePayload, resp)
            },
            logger: logger,
            secretStore: secrets
        )

        let engine = CyclingNavigationEngine(
            client: client,
            logger: logger,
            secretStore: secrets,
            uptimeClock: { clock.value }
        )

        let startWGS = NavigationGeoPoint(latitude: 22.5367, longitude: 113.9450)
        try await engine.startNavigation(
            originWGS84: startWGS,
            destination: dest,
            mode: .ebike,
            simpleMode: true,
            key: nil
        )
        XCTAssertEqual(routeCalls.value, 1)
        XCTAssertNotNil(engine.activeRoute)
        XCTAssertEqual(engine.hudState?.status, .navigating)
        XCTAssertEqual(engine.hudState?.simpleMode, true)
        XCTAssertNil(engine.hudState?.darkMapImageData)
        XCTAssertEqual(mapCalls.value, 0, "simpleMode skips static map fetch")
        XCTAssertTrue(logger.loggedMessages.contains { $0.contains("高德骑行导航已开始") })

        // Projected points remain normalized inside [-1, 1].
        for pt in engine.hudState?.projectedRoutePoints ?? [] {
            XCTAssertGreaterThanOrEqual(pt.x, -1.0)
            XCTAssertLessThanOrEqual(pt.x, 1.0)
            XCTAssertGreaterThanOrEqual(pt.y, -1.0)
            XCTAssertLessThanOrEqual(pt.y, 1.0)
        }

        // Off-route detection (> 65m for >= 4s) triggers reroute.
        let farWGS = NavigationGeoPoint(latitude: 22.5500, longitude: 113.9450)
        clock.value = 110.0
        engine.updateLocation(farWGS, headingDegrees: 0, simpleMode: true, key: nil)
        clock.value = 115.0
        engine.updateLocation(farWGS, headingDegrees: 0, simpleMode: true, key: nil)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(routeCalls.value, 2)

        // Arrival transition when within 25m of destination (convert GCJ destination back closely for WGS test).
        // Use a destination right at CoordinateTransform.wgs84ToGCJ02(arrivalWGS).
        let arrivalWGS = NavigationGeoPoint(latitude: 22.5393, longitude: 113.9460)
        let arrivalGCJ = CoordinateTransform.wgs84ToGCJ02(arrivalWGS)
        let exactDest = NavigationPOI(id: "D2", name: "终点", address: "路", location: arrivalGCJ)
        try await engine.startNavigation(originWGS84: startWGS, destination: exactDest, mode: .bike, simpleMode: false, key: nil)
        engine.updateLocation(arrivalWGS, headingDegrees: 90, simpleMode: false, key: nil)
        XCTAssertEqual(engine.hudState?.status, .arrived)
        XCTAssertNil(engine.hudState?.darkMapImageData)

        // Stopping immediately invalidates any in-flight async map task.
        engine.stopNavigation()
        XCTAssertNil(engine.activeRoute)
        XCTAssertNil(engine.hudState)
        try await Task.sleep(nanoseconds: 120_000_000)
        XCTAssertNil(engine.hudState, "Stale async tasks after stopNavigation must not repopulate hudState")
    }

    func testNonFiniteGPSAndHeadingProduceEmptyProjectedRoutePoints() async throws {
        let routePayload = Self.makeTwoStepRouteJSON()
        let mapFetchCalls = LockedCounter()
        let client = AmapWebServiceClient(
            transport: { url in
                if url.path.contains("staticmap") {
                    _ = mapFetchCalls.increment()
                }
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (routePayload, resp)
            }
        )
        let engine = CyclingNavigationEngine(client: client, uptimeClock: { 50.0 })
        let dest = NavigationPOI(
            id: "D1",
            name: "终点",
            address: "路",
            location: NavigationGeoPoint(latitude: 22.5365, longitude: 113.9510)
        )
        let startWGS = NavigationGeoPoint(latitude: 22.5367, longitude: 113.9450)
        try await engine.startNavigation(
            originWGS84: startWGS,
            destination: dest,
            mode: .ebike,
            simpleMode: true,
            key: "test_key"
        )
        XCTAssertFalse(engine.hudState?.projectedRoutePoints.isEmpty ?? true)

        let badInputs: [(NavigationGeoPoint, Double)] = [
            (NavigationGeoPoint(latitude: .nan, longitude: 113.9450), 0),
            (NavigationGeoPoint(latitude: 22.5367, longitude: .nan), 0),
            (NavigationGeoPoint(latitude: .nan, longitude: .nan), .nan),
            (NavigationGeoPoint(latitude: .infinity, longitude: 113.9450), 45),
            (NavigationGeoPoint(latitude: 22.5367, longitude: -.infinity), 45),
            (startWGS, .nan),
            (startWGS, .infinity),
            (startWGS, -.infinity)
        ]

        for (pt, heading) in badInputs {
            engine.updateLocation(pt, headingDegrees: heading, simpleMode: false, key: "test_key")
            XCTAssertEqual(
                engine.hudState?.projectedRoutePoints,
                [],
                "Non-finite input (\(pt.latitude), \(pt.longitude), \(heading)) must produce empty projectedRoutePoints"
            )
        }
        XCTAssertEqual(mapFetchCalls.value, 0, "Non-finite coordinates must not trigger static map requests")
    }
}
