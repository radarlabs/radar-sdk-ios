import CoreLocation
import XCTest

final class RadarE2EPermissionFlowTests: XCTestCase {
    func testRecordKeepsStepsInOrderWithSecondsSinceLaunch() {
        var flow = RadarE2EPermissionFlow()
        flow.record("sceneActive foregroundActive", atSeconds: 0.04)
        flow.record("requested whenInUse", atSeconds: 0.26)
        flow.record("requested whenInUse again", atSeconds: 3.26)
        XCTAssertEqual(
            flow.steps, ["0.0 s sceneActive foregroundActive", "0.3 s requested whenInUse", "3.3 s requested whenInUse again"])
    }

    func testReaskAsksWhileNotDeterminedInActiveScene() {
        XCTAssertEqual(RadarE2EPermissionFlow.reask(status: .notDetermined, sceneActive: true, runStarted: false), .ask)
    }

    func testReaskWaitsWhileNotDeterminedInInactiveScene() {
        XCTAssertEqual(RadarE2EPermissionFlow.reask(status: .notDetermined, sceneActive: false, runStarted: false), .wait)
    }

    func testReaskStopsOnceRunStarted() {
        XCTAssertEqual(RadarE2EPermissionFlow.reask(status: .notDetermined, sceneActive: true, runStarted: true), .stop)
    }

    func testReaskStopsOnceStatusChanged() {
        for status in [CLAuthorizationStatus.authorizedWhenInUse, .authorizedAlways, .denied, .restricted] {
            XCTAssertEqual(RadarE2EPermissionFlow.reask(status: status, sceneActive: true, runStarted: false), .stop, "\(status)")
        }
    }
}
