import CoreLocation
import XCTest

extension RadarMovementUITests {
    /// How far the killed-app journey moves: well past the 100 m bubble, whose exit relaunches the host, and short of the 500 m significant change that would relaunch it too.
    private nonisolated static let killedMoveMeters: CLLocationDistance = 400
    /// How long iOS may take to change the host's state. A region exit relaunched it in about 1.2 s on the iOS 26.2 simulator.
    private nonisolated static let stateChangeTimeout: TimeInterval = 30
    /// locationd reports an exit only from a region it has seen the device inside, and says nothing when it has.
    /// The SDK drops an exit that comes within `desiredSyncInterval` of its last track, 20 s in `presetResponsive`, and it counts across the kill.
    private nonisolated static let bubbleSettleSeconds: TimeInterval = 25
    /// How long the exit's track may take to reach the server after the relaunch, short of the 150 s timer whose track would replace its source.
    private nonisolated static let exitTrackTimeout: TimeInterval = 45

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
        let entered = GeofenceEvent(type: Self.entered, externalId: entryExit.externalId)
        let snapshot = try hold(host, form: form, for: [entered])

        let backgroundTracks = snapshot.respondedTracks.dropFirst(first.respondedTracks.count).filter { $0.foreground == false }
        XCTAssertTrue(
            backgroundTracks.contains { $0.distance(from: entryExit.center) <= Self.stopTolerance },
            "No background track was within \(Self.stopTolerance) m of \(entryExit.externalId)'s centre. \(describeLatestResult(of: host))")
        XCTAssertEqual(snapshot.trackIndexes(of: entered).count, 1, "\(entryExit.externalId) was not entered exactly once.")
        assertTracksSucceeded(snapshot, eventsInForeground: false)
    }

    // @TestmoId:1790
    func testMoveAfterSystemKillRelaunchesHostAndSendsTrack() throws {
        // Always the preset's own intervals: the server keeps only the last track's source, and a 10 s timer could replace the exit's before a read.
        let form = RadarE2ETrackingForm(preset: .responsive, script: .keepTracking, intervals: .preset)
        let server = try Self.stagingServer()
        let (host, _) = try launchJourney(form, fixtures: [], on: server, request: .always, answers: [.allowWhileUsing, .changeToAlwaysAllow])
        let settled = try settledBubble(of: host, form: form, for: Self.bubbleSettleSeconds)
        assertTracksSucceeded(settled)
        let lastTrackMs = try XCTUnwrap(settled.respondedTracks.last?.userUpdatedAtMs, "The last track before the kill had no user.updatedAt.")

        host.terminate()
        XCTAssertTrue(host.wait(for: .notRunning, timeout: Self.stateChangeTimeout), "The host still ran after the kill: state \(host.state.rawValue).")
        let moved = RadarE2EConfiguration.location.south(by: -Self.killedMoveMeters)
        Self.setDeviceLocation(moved)

        XCTAssertTrue(
            host.wait(for: .runningBackground, timeout: Self.stateChangeTimeout),
            "iOS did not relaunch the host in the background within \(Self.stateChangeTimeout) s of the move: state \(host.state.rawValue).")
        // No scene connects in a system relaunch, so the host has no label and only the server can show the track.
        assertServerUser(
            try XCTUnwrap(host.launchEnvironment[RadarE2EEnvironment.userID]), near: moved, stoppedAsOfMs: nil, updatedNotBeforeMs: lastTrackMs + 1,
            source: "GEOFENCE_EXIT", geofences: [], within: Self.exitTrackTimeout, on: server)
    }
}
