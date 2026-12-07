import ERideDomain
import Foundation
import XCTest
@testable import ERideNavigation

final class CoordinateTransformTests: XCTestCase {
    func testWGS84ToGCJ02BeijingShiftAndOverseasPassthrough() {
        let bjWGS = NavigationGeoPoint(latitude: 39.9087, longitude: 116.3975)
        let bjGCJ = CoordinateTransform.wgs84ToGCJ02(bjWGS)
        let shiftMeters = bjWGS.distanceMeters(to: bjGCJ)
        XCTAssertGreaterThan(shiftMeters, 200)
        XCTAssertLessThan(shiftMeters, 900)

        let shWGS = NavigationGeoPoint(latitude: 31.2304, longitude: 121.4737)
        let shGCJ = CoordinateTransform.wgs84ToGCJ02(shWGS)
        let shShift = shWGS.distanceMeters(to: shGCJ)
        XCTAssertGreaterThan(shShift, 200)
        XCTAssertLessThan(shShift, 900)

        // Outside mainland China bounding box remains unchanged.
        let sfWGS = NavigationGeoPoint(latitude: 37.7749, longitude: -122.4194)
        XCTAssertEqual(CoordinateTransform.wgs84ToGCJ02(sfWGS), sfWGS)

        // Non-finite input guarded cleanly.
        let nanPt = NavigationGeoPoint(latitude: .nan, longitude: 116.3975)
        let transformedNaN = CoordinateTransform.wgs84ToGCJ02(nanPt)
        XCTAssertTrue(transformedNaN.latitude.isNaN)
    }
}
