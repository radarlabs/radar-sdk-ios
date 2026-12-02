import XCTest

final class RadarTrackOncePermissionUITests: RadarE2EPermissionUITestCase {
    // @TestmoId:1761
    func testTrackOnceAfterAllowWhileUsing() throws {
        let result = try run(.trackOnce, request: .whenInUse, answers: [.allowWhileUsing])
        assertForegroundSuccess(result)
        XCTAssertEqual(result.locationAuthorization, "authorizedWhenInUse")
    }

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

    // @TestmoId:1775
    func testTrackOnceWithHighAccuracy() throws {
        let result = try run(.trackOnce, request: .whenInUse, answers: [.allowWhileUsing], form: .desiredAccuracy(.high, beacons: false))
        assertForegroundSuccess(result)
    }

    // @TestmoId:1776
    func testTrackOnceWithMediumAccuracy() throws {
        let result = try run(.trackOnce, request: .whenInUse, answers: [.allowWhileUsing], form: .desiredAccuracy(.medium, beacons: false))
        assertForegroundSuccess(result)
    }

    // @TestmoId:1777
    func testTrackOnceWithLowAccuracy() throws {
        let result = try run(.trackOnce, request: .whenInUse, answers: [.allowWhileUsing], form: .desiredAccuracy(.low, beacons: false))
        assertForegroundSuccess(result)
    }

    func testTrackOnceWithMediumAccuracyAndBeacons() throws {
        let result = try run(.trackOnce, request: .whenInUse, answers: [.allowWhileUsing], form: .desiredAccuracy(.medium, beacons: true))
        assertForegroundSuccess(result)
    }

    // @TestmoId:1774
    func testTrackOnceWithLocationAfterDontAllow() throws {
        let result = try run(.trackOnce, request: .whenInUse, answers: [.dontAllow], form: .location)
        assertForegroundSuccess(result, source: "MANUAL_LOCATION")
        XCTAssertEqual(result.locationAuthorization, "denied")
    }

    func testTrackOnceWithInvalidFormFails() throws {
        let invalidForm = "prj_test_pk_SENTINEL"
        let result = try run(.trackOnce, request: .noRequest, answers: [], formJSON: invalidForm)
        XCTAssertEqual(result.status, "FAILED", "\(result)")
        XCTAssertEqual(result.trackRequestCount, 0)
        XCTAssertFalse(try XCTUnwrap(result.failure).contains(invalidForm))
    }
}
