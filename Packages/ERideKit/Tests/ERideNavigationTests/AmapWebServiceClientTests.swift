import CoreGraphics
import ERideDomain
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import ERideNavigation

final class AmapWebServiceClientTests: XCTestCase {
    func testInputTipsAndRouteV5JSONParsersAndError10009Hint() throws {
        let tipsJSON = Data(#"{"status":"1","info":"OK","tips":[{"id":"B001","name":"科技园南区","address":"深南大道","location":"113.9522,22.5364"},{"id":"B002","name":"无效坐标","location":"bad"},{"id":"B003","name":"","location":"113.95,22.53"}]}"#.utf8)
        let origin = NavigationGeoPoint(latitude: 22.5300, longitude: 113.9500)
        let pois = try AmapWebServiceClient.parseInputTipsJSON(tipsJSON, originWGS84: origin)
        XCTAssertEqual(pois.count, 1)
        XCTAssertEqual(pois[0].id, "B001")
        XCTAssertEqual(pois[0].name, "科技园南区")
        XCTAssertNotNil(pois[0].distanceMeters)

        let routeJSON = Data("""
        {
          "status":"1","info":"OK",
          "route":{
            "paths":[{
              "distance":"3200",
              "cost":{"duration":"640"},
              "steps":[
                {"instruction":"沿阜荣街向北骑行200米左转","road_name":"阜荣街","action":"左转","step_distance":"200","cost":{"duration":"45"},"polyline":"113.9500,22.5340;113.9500,22.5358"},
                {"instruction":"右前方进入辅路","road":"辅路","action":"向右前方","step_distance":"300","duration":"60","polyline":"113.9500,22.5358;113.9510,22.5365"},
                {"instruction":"到达终点","action":"","step_distance":"50","duration":"15","polyline":"113.9510,22.5365"}
              ]
            }]
          }
        }
        """.utf8)
        let route = try AmapWebServiceClient.parseRouteV5JSON(routeJSON, destination: pois[0], mode: .ebike)
        XCTAssertEqual(route.totalDistanceMeters, 3200)
        XCTAssertEqual(route.totalDurationSeconds, 640)
        XCTAssertEqual(route.steps.count, 3)
        XCTAssertEqual(route.steps[0].maneuver, .turnLeft)
        XCTAssertEqual(route.steps[1].maneuver, .slightRight)
        XCTAssertEqual(route.steps[2].maneuver, .destination)

        let errJSON = Data(#"{"status":"0","info":"USERKEY_PLAT_NOMATCH","infocode":"10009"}"#.utf8)
        XCTAssertThrowsError(try AmapWebServiceClient.parseInputTipsJSON(errJSON, originWGS84: nil)) { error in
            XCTAssertTrue(error.localizedDescription.contains("Web服务"))
        }

        let emptyRouteJSON = Data(#"{"status":"1","route":{"paths":[]}}"#.utf8)
        XCTAssertThrowsError(try AmapWebServiceClient.parseRouteV5JSON(emptyRouteJSON, destination: pois[0], mode: .bike)) { error in
            XCTAssertEqual(error as? AmapWebServiceClient.AmapError, .noRouteFound)
        }
    }

    func testSecretStoreKeyResolutionLoggerRegistrationAndTransportErrors() async throws {
        let logger = MockRideLogger()
        let secrets = MockSecretStore()
        let capturedURLs = LockedBox<[URL]>([])

        let client = AmapWebServiceClient(
            transport: { url in
                capturedURLs.modify { $0.append(url) }
                let body = Data(#"{"status":"1","info":"OK","tips":[{"id":"P1","name":"测试地点","address":"测试路","location":"116.40,39.91"}]}"#.utf8)
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (body, resp)
            },
            logger: logger,
            secretStore: secrets
        )

        // Missing key in both explicit param and secret store throws missingKey.
        do {
            _ = try await client.validateKey(nil)
            XCTFail("Expected missingKey error")
        } catch let err as AmapWebServiceClient.AmapError {
            XCTAssertEqual(err, .missingKey)
        }

        // Corrupted secret store logs warning and returns nil.
        secrets.injectGlobalCorruption(scope: AmapWebServiceClient.defaultCredentialScope, key: AmapWebServiceClient.defaultCredentialKey, reason: "bad utf8")
        XCTAssertNil(client.resolveKey(nil))
        XCTAssertTrue(logger.loggedMessages.contains { $0.contains("高德 Key 读取损坏") })

        // Saving a key allows nil-key calls and registers the secret with logger.
        try client.saveAPIKey("  secret_amap_key_999  ")
        let msg = try await client.validateKey(nil)
        XCTAssertTrue(msg.contains("校验通过"))
        XCTAssertTrue(logger.registeredSecrets.contains("secret_amap_key_999"))
        XCTAssertEqual(capturedURLs.value.count, 1)

        let pois = try await client.searchPOI(query: "测试", around: NavigationGeoPoint(latitude: 39.9, longitude: 116.4), key: nil)
        XCTAssertEqual(pois.count, 1)
        XCTAssertTrue(capturedURLs.value.last?.absoluteString.contains("location=") == true)

        try client.clearAPIKey()
        XCTAssertEqual(client.loadSavedKeyResult(), .notConfigured)

        // HTTP 500 error propagates as AmapError.apiError.
        let errorClient = AmapWebServiceClient(
            transport: { url in
                let resp = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)!
                return (Data(), resp)
            },
            logger: logger
        )
        do {
            _ = try await errorClient.validateKey("explicit_key_123")
            XCTFail("Expected HTTP 500 apiError")
        } catch let err as AmapWebServiceClient.AmapError {
            XCTAssertEqual(err, .apiError(info: "HTTP 500", infocode: "500"))
        }
    }

    func testProcessDarkMapTileProducesValidJPEGFromSyntheticPNG() throws {
        let client = AmapWebServiceClient()
        let pngData = try makeSyntheticPNGData(width: 120, height: 120)
        XCTAssertGreaterThan(pngData.count, 200)

        let jpegData = try XCTUnwrap(client.processDarkMapTile(pngData))
        XCTAssertGreaterThan(jpegData.count, 100)
        XCTAssertEqual(Array(jpegData.prefix(2)), [0xFF, 0xD8])
        XCTAssertEqual(Array(jpegData.suffix(2)), [0xFF, 0xD9])

        // Corrupt or tiny inputs safely return nil.
        XCTAssertNil(client.processDarkMapTile(Data([0x00, 0x01, 0x02])))
    }

    private func makeSyntheticPNGData(width: Int, height: Int) throws -> Data {
        let space = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue
        let ctx = try XCTUnwrap(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: space,
            bitmapInfo: bitmapInfo
        ))
        ctx.setFillColor(CGColor(srgbRed: 0.9, green: 0.92, blue: 0.95, alpha: 1.0))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.setFillColor(CGColor(srgbRed: 0.2, green: 0.4, blue: 0.8, alpha: 1.0))
        ctx.fill(CGRect(x: 20, y: 20, width: width - 40, height: height - 40))
        let img = try XCTUnwrap(ctx.makeImage())
        let out = NSMutableData()
        let dest = try XCTUnwrap(CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(dest, img, nil)
        XCTAssertTrue(CGImageDestinationFinalize(dest))
        return out as Data
    }
}
