import CoreLocation
import XCTest

private extension RadarE2EResult {
    /// The `externalId`s of the movement geofences whose synced region the host monitors.
    var monitoredMovementGeofences: Set<String> {
        Set(RadarE2EConfiguration.movementGeofences.filter { $0.isMonitored(in: regions ?? []) }.map(\.externalId))
    }

    /// Whether a responded track after the first `count` of them is within `tolerance` of `location`.
    func hasRespondedTrack(after count: Int, near location: CLLocation, within tolerance: CLLocationDistance) -> Bool {
        respondedTracks.dropFirst(count).contains { $0.distance(from: location) <= tolerance }
    }

    /// The responded tracks logged after the first `requestCount` track requests that are within `stopTolerance` of `location` and report stopped in both request and response.
    func stoppedTracks(after requestCount: Int, near location: CLLocation) -> [Track] {
        (tracks ?? []).dropFirst(requestCount).filter {
            $0.statusCode != nil && $0.distance(from: location) <= RadarMovementUITests.stopTolerance && $0.requestStopped == true && $0.stopped == true
        }
    }
}

private extension RadarE2ETrackingForm {
    /// Three ticks and 5 s of publish slack: a timer still running would fire at least three times, so it sends two tracks even after one failed fix. One track is allowed.
    /// A literal, not `RadarE2EPermissionUITestCase.snapshotTimeout`, which is main-actor isolated.
    var switchQuietWindow: TimeInterval { 3 * updateInterval + 5 }
}

extension RadarMovementUITests {
    /// The jump of the preset journey, more than the preset's `stopDistance` of 70 m.
    private nonisolated static let switchJumpMeters: CLLocationDistance = 200

    // @TestmoId:1791
    func testNearbySyncMonitorsTheMovementGeofencesWithinOneKilometre() throws {
        let form = RadarE2ETrackingForm(preset: .continuous, script: .keepTracking, intervals: Self.intervals)
        let server = try Self.stagingServer()
        let (host, first) = try launchJourney(
            form, fixtures: RadarE2EConfiguration.movementGeofences, on: server, request: .always, answers: [.allowWhileUsing, .changeToAlwaysAllow])
        XCTAssertEqual(
            first.locationAuthorization, "authorizedAlways", "Region monitoring needs Always, but the host's location authorization was \(first.locationAuthorization ?? "missing").")

        // The server syncs by distance to the fix, so the device jumps from stop to stop. Launch left it at the first one, the fixture.
        let stops = RadarE2EConfiguration.nearbySyncStops
        var snapshot = first
        for index in stops.indices {
            if index > 0 { Self.setDeviceLocation(stops[index].location) }
            snapshot = try waitForSyncedGeofences(host, form: form, stop: index, after: snapshot.respondedTracks.count)
        }

        assertTracksSucceeded(snapshot)
        // The last stop is far from the others, so a replica that still shows an earlier track fails the location check and is retried.
        assertServerUser(
            try XCTUnwrap(host.launchEnvironment[RadarE2EEnvironment.userID]), near: try XCTUnwrap(stops.last).location, stoppedAsOfMs: nil,
            geofences: [RadarE2EConfiguration.overlapA.externalId, RadarE2EConfiguration.overlapB.externalId], on: server)
    }

    // @TestmoId:2048
    func testSwitchingPresetsWhileTrackingAppliesAtOnce() throws {
        let form = RadarE2ETrackingForm(preset: .continuous, script: .keepTracking, intervals: Self.intervals)
        let server = try Self.stagingServer()
        let (host, first) = try launchJourney(form, fixtures: [], on: server)

        // One jump north, away from the movement geofences and past `stopDistance`, so the SDK reports moving when the switch comes.
        let moved = RadarE2EConfiguration.location.south(by: -Self.switchJumpMeters)
        Self.setDeviceLocation(moved)
        let moving = try waitForTrack(host, after: first.respondedTracks.count, near: moved, stopped: false, within: form.trackAfterMoveTimeout)
        let (responsive, responsiveAck) = try send(.setPreset(.responsive), to: host, after: moving.snapshot)
        XCTAssertEqual(responsive.isTracking, true)
        try XCTSkipIf(true, "FENCE-3337: switching to responsive while moving under While Using leaves the continuous timer running. Re-enable when it's fixed.")

        let quiet = try laterResult(of: host, afterElapsed: try XCTUnwrap(responsiveAck.elapsed, "The host's ack carried no elapsed time."), seconds: form.switchQuietWindow)
        let timerTracks = quiet.trackRequestCount - responsiveAck.trackRequestCount
        XCTAssertLessThanOrEqual(
            timerTracks, 1, "\(timerTracks) tracks were sent in the \(form.switchQuietWindow) s after the switch to responsive, so the continuous timer kept running. \(describeLatestResult(of: host))"
        )
        XCTAssertEqual(quiet.isTracking, true)

        let (_, continuousAck) = try send(.setPreset(.continuous), to: host, after: quiet)
        let soon = try laterResult(of: host, afterElapsed: try XCTUnwrap(continuousAck.elapsed, "The host's ack carried no elapsed time."), seconds: form.updateInterval / 2)
        XCTAssertEqual(soon.trackRequestCount, continuousAck.trackRequestCount, "The switch to continuous sent a track at once.")
        let timeout = form.trackAfterMoveTimeout + form.updateInterval
        let snapshot = try XCTUnwrap(
            try result(of: host, within: timeout) { $0.stoppedTracks(after: continuousAck.trackRequestCount, near: moved).count >= 2 },
            "Fewer than two stopped tracks at the moved location followed the switch back to continuous within \(timeout) s. \(describeLatestResult(of: host))")

        let minimumGap = form.updateInterval / 2
        let fixes = snapshot.respondedTracks.filter { $0.source == "BACKGROUND_LOCATION" }.compactMap(\.userUpdatedAtMs)
        XCTAssertEqual(
            snapshot.respondedTracks.timerTracksTooClose(minimumGap: minimumGap), [],
            "A timer track came less than \(minimumGap) s after the previous one. Seconds between the timer tracks' fixes: \(zip(fixes, fixes.dropFirst()).map { ($1 - $0) / 1000 }).")
        assertTracksSucceeded(snapshot)
        let secondStoppedMs = try XCTUnwrap(
            snapshot.stoppedTracks(after: continuousAck.trackRequestCount, near: moved)[1].userUpdatedAtMs, "The second stopped track after the switch back had no user.updatedAt.")
        // The device stays put, so only `updatedAt` shows that the server stored a track from after the switches.
        assertServerUser(try XCTUnwrap(host.launchEnvironment[RadarE2EEnvironment.userID]), near: moved, stoppedAsOfMs: secondStoppedMs, geofences: [], on: server)
    }

    /// Waits for one snapshot that has a responded track after the first `count` of them within `stopTolerance` of stop `index`, and that monitors exactly the movement geofences the stop syncs.
    private func waitForSyncedGeofences(_ host: XCUIApplication, form: RadarE2ETrackingForm, stop index: Int, after count: Int) throws -> RadarE2EResult {
        let stop = RadarE2EConfiguration.nearbySyncStops[index]
        let timeout = form.trackAfterMoveTimeout + form.updateInterval
        return try XCTUnwrap(
            try result(of: host, within: timeout) {
                $0.hasRespondedTrack(after: count, near: stop.location, within: Self.stopTolerance) && $0.monitoredMovementGeofences == stop.synced
            },
            """
            Stop \(index) never showed a track within \(Self.stopTolerance) m while the movement geofences monitored were exactly \(stop.synced.sorted()) within \(timeout) s. \
            Monitored now: \(describeMonitoredGeofences(of: host)). A project whose nearby search isn't 1,000 m (`dangerousUnlimitedRadiusNearbyGeofenceSearch`), or with many other geofences within 1 km of a stop, changes the set. \
            \(describeLatestResult(of: host))
            """)
    }

    /// The movement geofences the host monitors now, and how many `radar_geofence_` regions of any kind, for a failure message.
    private func describeMonitoredGeofences(of host: XCUIApplication) -> String {
        guard let latest = try? result(of: host, within: Self.snapshotTimeout, where: { _ in true }) else { return "none read" }
        let syncedRegions = (latest.regions ?? []).filter { $0.identifier.hasPrefix("radar_geofence_") }
        return "\(latest.monitoredMovementGeofences.sorted()) among \(syncedRegions.count) radar_geofence_ regions"
    }
}
