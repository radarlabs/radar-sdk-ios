import CoreLocation
import XCTest

private extension RadarE2EResult {
    /// The tracks whose server response the host has logged.
    var respondedTracks: [Track] { (tracks ?? []).filter { $0.statusCode != nil } }
}

final class RadarTrackingPermissionUITests: RadarE2EPermissionUITestCase {
    /// `startTracking` sends nothing at once. It schedules the 30 s timer, so the first track comes on the first tick.
    private static let firstTrackTimeout: TimeInterval = 45
    /// Counted from launch: the second track is one more 30 s tick after the first.
    private static let secondTrackTimeout: TimeInterval = 90
    private static let fixtureTolerance: CLLocationDistance = 100

    private func launchTracking(
        _ form: RadarE2ETrackingForm, request: RadarE2EPermissionRequest, answers: [PromptAnswer]
    ) throws -> XCUIApplication {
        let formJSON = try XCTUnwrap(String(data: JSONEncoder().encode(form), encoding: .utf8))
        return try launch(.startTracking, request: request, answers: answers, environment: [RadarE2EEnvironment.trackingForm: formJSON])
    }

    private func distance(of track: RadarE2EResult.Track, from location: CLLocation) -> CLLocationDistance {
        guard let latitude = track.latitude, let longitude = track.longitude else { return .infinity }
        return CLLocation(latitude: latitude, longitude: longitude).distance(from: location)
    }

    func testStartTrackingContinuousSendsTracks() throws {
        let host = try launchTracking(
            RadarE2ETrackingForm(preset: .continuous, script: .keepTracking), request: .whenInUse, answers: [.allowWhileUsing])
        let launched = Date()

        _ = try XCTUnwrap(
            try result(of: host, within: Self.firstTrackTimeout) { !$0.respondedTracks.isEmpty },
            "No track got a response within \(Self.firstTrackTimeout) s.")
        let snapshot = try XCTUnwrap(
            try result(of: host, within: launched.addingTimeInterval(Self.secondTrackTimeout).timeIntervalSinceNow) {
                $0.respondedTracks.count >= 2
            },
            "A second track did not get a response within \(Self.secondTrackTimeout) s of launch.")

        for track in snapshot.respondedTracks {
            XCTAssertTrue(track.userIdMatches)
            XCTAssertEqual(track.foreground, true)
            XCTAssertEqual(track.source, "BACKGROUND_LOCATION")
            XCTAssertEqual(track.statusCode, 200)
            XCTAssertLessThan(
                distance(of: track, from: RadarE2EConfiguration.location), Self.fixtureTolerance,
                "A track location was \(String(describing: track.latitude)), \(String(describing: track.longitude)), more than 100 m from the fixture.")
        }
        XCTAssertEqual(snapshot.isTracking, true)
        XCTAssertNil(snapshot.failure)
    }
}
