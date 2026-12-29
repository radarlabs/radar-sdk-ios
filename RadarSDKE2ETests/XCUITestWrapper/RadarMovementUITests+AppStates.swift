import CoreLocation
import XCTest

extension RadarMovementUITests {
    /// How far the killed-app journey moves: well past the 100 m bubble, whose exit relaunches the host, and short of the 500 m significant change that would relaunch it too.
    private nonisolated static let killedMoveMeters: CLLocationDistance = 400
    /// How long iOS may take to change the host's state. A region exit relaunched it in about 1.2 s on the iOS 26.2 simulator.
    private nonisolated static let stateChangeTimeout: TimeInterval = 30
    /// locationd reports an exit only from a region it has seen the device inside, and says nothing when it has.
    private nonisolated static let bubbleSettleSeconds: TimeInterval = 10

    // @TestmoId:1788
    func testBackgroundMoveSendsTracksAndEntersGeofenceOnce() throws {
        let form = RadarE2ETrackingForm(preset: .continuous, script: .keepTracking, intervals: Self.intervals)
        let entryExit = RadarE2EConfiguration.entryExit
        let server = try Self.stagingServer()
        let (host, first) = try launchJourney(form, fixtures: [entryExit], on: server, request: .always, answers: [.allowWhileUsing, .changeToAlwaysAllow])

        XCUIDevice.shared.press(.home)
        XCTAssertTrue(host.wait(for: .runningBackground, timeout: Self.stateChangeTimeout), "The host was not running in the background: state \(host.state.rawValue).")
        Self.setDeviceLocation(entryExit.center)
        // A background host's label can't be read, so the server shows when the track arrived.
        assertServerUser(
            try XCTUnwrap(host.launchEnvironment[RadarE2EEnvironment.userID]), near: entryExit.center, stoppedAsOfMs: nil, geofences: [entryExit.externalId],
            within: form.trackAfterMoveTimeout, on: server)

        host.activate()
        // One more track after the entry, so a duplicate entry shows before the count.
        let snapshot = try XCTUnwrap(
            try result(of: host, within: form.trackAfterMoveTimeout) { result in
                let tracks = result.respondedTracks
                guard let entry = tracks.firstIndex(where: { $0.entries(into: entryExit) > 0 }) else { return false }
                return tracks.count > entry + 1
            },
            "The host published no entry into \(entryExit.externalId) with a later track within \(form.trackAfterMoveTimeout) s of returning to the foreground. \(describeLatestResult(of: host))")

        let backgroundTracks = snapshot.respondedTracks.dropFirst(first.respondedTracks.count).filter { $0.foreground == false }
        XCTAssertTrue(
            backgroundTracks.contains { $0.distance(from: entryExit.center) <= Self.stopTolerance },
            "No background track was within \(Self.stopTolerance) m of \(entryExit.externalId)'s centre. \(describeLatestResult(of: host))")
        XCTAssertEqual(snapshot.respondedTracks.map { $0.entries(into: entryExit) }.reduce(0, +), 1, "\(entryExit.externalId) was not entered exactly once.")
        assertTracksSucceeded(snapshot, eventsInForeground: false)
    }

    // @TestmoId:1790
    func testMoveAfterSystemKillRelaunchesHostAndSendsTrack() throws {
        let form = RadarE2ETrackingForm(preset: .responsive, script: .keepTracking, intervals: Self.intervals)
        let server = try Self.stagingServer()
        let (host, first) = try launchJourney(form, fixtures: [], on: server, request: .always, answers: [.allowWhileUsing, .changeToAlwaysAllow])
        let settled = try laterResult(of: host, after: first, seconds: Self.bubbleSettleSeconds)
        let bubbled = try XCTUnwrap(
            try result(of: host, within: form.trackAfterMoveTimeout) { $0.bubbleRegions.count == 1 },
            "The host did not monitor one bubble geofence before the kill. \(describeLatestResult(of: host))")
        assertTracksSucceeded(settled)
        let lastTrackMs = try XCTUnwrap(bubbled.respondedTracks.last?.userUpdatedAtMs, "The last track before the kill had no user.updatedAt.")

        host.terminate()
        XCTAssertTrue(host.wait(for: .notRunning, timeout: Self.stateChangeTimeout), "The host still ran after the kill: state \(host.state.rawValue).")
        let moved = RadarE2EConfiguration.location.south(by: -Self.killedMoveMeters)
        Self.setDeviceLocation(moved)

        XCTAssertTrue(
            host.wait(for: .runningBackground, timeout: Self.stateChangeTimeout),
            "iOS did not relaunch the host in the background within \(Self.stateChangeTimeout) s of the move: state \(host.state.rawValue).")
        // No scene connects in a system relaunch, so the host has no label and only the server can show the track.
        // The relaunched SDK's timer can send the next track before the server is read, so its source counts too.
        assertServerUser(
            try XCTUnwrap(host.launchEnvironment[RadarE2EEnvironment.userID]), near: moved, stoppedAsOfMs: nil, updatedNotBeforeMs: lastTrackMs + 1,
            sources: ["GEOFENCE_EXIT", "BACKGROUND_LOCATION"], geofences: [], within: form.trackAfterMoveTimeout, on: server)
    }
}

private extension RadarE2EResult.Track {
    /// How many entry events into `spec` this track's response carries.
    func entries(into spec: RadarE2EGeofenceSpec) -> Int {
        (events ?? []).filter { $0.type == RadarMovementUITests.entered && $0.geofenceExternalId == spec.externalId }.count
    }
}
