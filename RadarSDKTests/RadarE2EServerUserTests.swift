import CoreLocation
import XCTest

/// The checks a journey makes on the user `RadarE2EServer` returns.
final class RadarE2EServerUserTests: XCTestCase {
    private static let fixtureLocation = CLLocation(latitude: 40.78382, longitude: -73.97536)

    /// A server user at the fixture, in no geofence, unless a parameter says otherwise.
    private func serverUser(
        userId: String? = "ios-e2e-1", latitude: Double? = 40.78382, stopped: Bool? = nil, source: String? = nil, updatedAt: String? = nil,
        geofences: [(tag: String, externalId: String)] = []
    ) -> RadarE2EServerUser {
        RadarE2EServerUser(
            userId: userId, location: latitude.map { RadarE2EGeoJSONPoint(coordinates: [-73.97536, $0]) }, stopped: stopped, source: source, updatedAt: updatedAt,
            geofences: geofences.map { RadarE2EServerUser.Geofence(tag: $0.tag, externalId: $0.externalId) })
    }

    private func mismatch(of user: RadarE2EServerUser, stopped: Bool? = nil, sources: Set<String>? = nil, geofences: Set<String> = []) -> String? {
        user.mismatch(userId: "ios-e2e-1", near: Self.fixtureLocation, within: 100, stopped: stopped, sources: sources, geofences: geofences)
    }

    func testServerUserMatchesWhenIdLocationAndTaggedGeofencesAgree() {
        XCTAssertNil(mismatch(of: serverUser(geofences: [(tag: "e2e-movement", externalId: "overlap-a")]), geofences: ["overlap-a"]))
    }

    func testServerUserNamesUserIdWhenItDiffers() {
        XCTAssertEqual(mismatch(of: serverUser(userId: "ios-e2e-2")), "user.userId was not this run's user ID.")
    }

    func testServerUserNamesLocationWhenFartherThanTolerance() {
        // 0.001 degrees of latitude is about 111 m.
        XCTAssertEqual(mismatch(of: serverUser(latitude: 40.78482)), "user.location was 111 m from the expected location, not within 100 m.")
    }

    func testServerUserNamesLocationWhenMissing() {
        XCTAssertEqual(mismatch(of: serverUser(latitude: nil)), "user.location was missing.")
    }

    func testServerUserNamesStoppedOnlyWhenItDiffersFromTheExpectedValue() {
        let cases: [((server: Bool?, expected: Bool?), text: String?)] = [
            ((true, true), nil),
            ((false, false), nil),
            ((false, true), "user.stopped was false, not true."),
            ((nil, true), "user.stopped was missing, not true."),
            ((true, nil), nil),
        ]
        for (inputs, text) in cases {
            XCTAssertEqual(mismatch(of: serverUser(stopped: inputs.server), stopped: inputs.expected), text, "\(inputs)")
        }
    }

    func testServerUserNamesSourceOnlyWhenItIsNotAnExpectedOne() {
        let cases: [((server: String?, expected: Set<String>?), text: String?)] = [
            (("GEOFENCE_EXIT", ["GEOFENCE_EXIT", "BACKGROUND_LOCATION"]), nil),
            (("FOREGROUND_LOCATION", ["GEOFENCE_EXIT", "BACKGROUND_LOCATION"]), #"user.source was FOREGROUND_LOCATION, not one of ["BACKGROUND_LOCATION", "GEOFENCE_EXIT"]."#),
            ((nil, ["GEOFENCE_EXIT"]), #"user.source was missing, not one of ["GEOFENCE_EXIT"]."#),
            (("FOREGROUND_LOCATION", nil), nil),
        ]
        for (inputs, text) in cases {
            XCTAssertEqual(mismatch(of: serverUser(source: inputs.server), sources: inputs.expected), text, "\(inputs)")
        }
    }

    func testServerUserNamesUpdatedAtOnlyWhenOlderThanTheTrackItMustHaveSeen() {
        let cases: [(updatedAt: String?, text: String?)] = [
            ("2026-01-02T03:04:05.678Z", nil),
            ("2026-01-02T03:04:05.677Z", "user.updatedAt was 1 ms before the track the test waited on."),
            (nil, "user.updatedAt was missing or not a timestamp."),
        ]
        for (updatedAt, text) in cases {
            XCTAssertEqual(serverUser(updatedAt: updatedAt).staleness(notBeforeMs: 1_767_323_045_678), text, "\(String(describing: updatedAt))")
        }
    }

    func testServerUserNamesGeofencesWhenTaggedSetDiffers() {
        let user = serverUser(geofences: [(tag: "e2e-movement", externalId: "overlap-a")])

        XCTAssertEqual(
            mismatch(of: user, geofences: ["overlap-a", "overlap-b"]),
            #"user.geofences with tag e2e-movement were ["overlap-a"], not ["overlap-a", "overlap-b"]."#)
    }

    func testServerUserIgnoresGeofencesWithOtherTags() {
        XCTAssertNil(mismatch(of: serverUser(geofences: [(tag: "elsewhere", externalId: "stray")])))
    }
}
