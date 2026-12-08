import XCTest

final class RadarTrackOncePermissionUITests: RadarE2EPermissionUITestCase {
    // @TestmoId:1770
    func testTrackOnceAfterAllowOnce() throws {
        let result = try run(.trackOnce, request: .whenInUse, answers: [.allowOnce])
        assertForegroundSuccess(result)
        XCTAssertEqual(result.locationAuthorization, "authorizedWhenInUse")
    }

    // @TestmoId:1764
    func testTrackOnceAfterDontAllow() throws {
        let result = try run(.trackOnce, request: .whenInUse, answers: [.dontAllow])
        XCTAssertEqual(result.status, "ERROR_PERMISSIONS", "\(result)")
        XCTAssertEqual(result.trackRequestCount, 0)
        XCTAssertEqual(result.locationAuthorization, "denied")
    }

    // @TestmoId:1771
    func testTrackOnceAfterChangeToAlwaysAllow() throws {
        let result = try run(.trackOnce, request: .always, answers: [.allowWhileUsing, .changeToAlwaysAllow])
        assertForegroundSuccess(result)
        XCTAssertEqual(result.locationAuthorization, "authorizedAlways")
    }

    // @TestmoId:1772
    func testTrackOnceAfterKeepOnlyWhileUsing() throws {
        let result = try run(.trackOnce, request: .always, answers: [.allowWhileUsing, .keepOnlyWhileUsing])
        assertForegroundSuccess(result)
        XCTAssertEqual(result.locationAuthorization, "authorizedWhenInUse")
    }

    // @TestmoId:1761
    // @TestmoId:1775
    // @TestmoId:1776
    // @TestmoId:1777
    func testTrackOnceWithEachAccuracyAfterAllowWhileUsing() throws {
        let host = try launch(.trackOnce, request: .whenInUse, answers: [.allowWhileUsing])
        func assertSucceededWhileUsing() throws {
            let result = try trackOnceResult(of: host)
            assertForegroundSuccess(result)
            XCTAssertEqual(result.locationAuthorization, "authorizedWhenInUse")
        }
        try XCTContext.runActivity(named: "trackOnce \(RadarE2ETrackOnceForm.plain)") { _ in try assertSucceededWhileUsing() }

        let relaunchForms: [RadarE2ETrackOnceForm] = [
            .desiredAccuracy(.high, beacons: false),
            .desiredAccuracy(.medium, beacons: false),
            .desiredAccuracy(.low, beacons: false),
            .desiredAccuracy(.medium, beacons: true),
        ]
        for form in relaunchForms {
            try XCTContext.runActivity(named: "trackOnce \(form)") { _ in
                try relaunch(host, form: form)
                try assertSucceededWhileUsing()
            }
        }
    }

    // @TestmoId:1774
    func testTrackOnceWithLocationAfterDontAllow() throws {
        let result = try run(.trackOnce, request: .whenInUse, answers: [.dontAllow], form: .location)
        assertForegroundSuccess(result, source: "MANUAL_LOCATION")
        XCTAssertEqual(result.locationAuthorization, "denied")
    }
}
