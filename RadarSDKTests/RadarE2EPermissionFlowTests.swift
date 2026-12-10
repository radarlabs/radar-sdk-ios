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
}
