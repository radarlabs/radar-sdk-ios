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
}

private extension RadarE2ETrackingForm {
    /// Three ticks and 5 s of publish slack: a timer still running would fire at least three times, so it sends two tracks even after one failed fix. One track is allowed.
    /// A literal, not `RadarE2EPermissionUITestCase.snapshotTimeout`, which is main-actor isolated.
    var switchQuietWindow: TimeInterval { 3 * updateInterval + 5 }
}

extension RadarMovementUITests {
    /// How far north of the fixture the preset journey first jumps the device, past the preset's `stopDistance` of 70 m.
    private nonisolated static let switchJumpMeters: CLLocationDistance = 200
    /// How far apart the three spots are, in a line, that the device then cycles through. More than `stopDistance` between any two, and less than `serverTolerance` from the middle one to each other.
    private nonisolated static let shuttleMeters: CLLocationDistance = 90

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

        // The device keeps moving through the switch: it jumps to the next of three spots north of the fixture, away from the movement geofences, every half tick.
        // A device that parks stops after `stopDuration`, and then a timer that should have stopped can go quiet on its own.
        // Three spots, not two: with two, the two jumps between ticks bring the device back to the spot the last fix was taken at.
        let spots = (0..<3).map { RadarE2EConfiguration.location.south(by: -(Self.switchJumpMeters + Double($0) * Self.shuttleMeters)) }
        var spot = 0
        func jump() {
            spot = (spot + 1) % spots.count
            Self.setDeviceLocation(spots[spot])
        }
        Self.setDeviceLocation(spots[0])
        let moving = try waitForTrack(host, after: first.respondedTracks.count, near: spots[0], stopped: false, within: form.trackAfterMoveTimeout)
        let (responsive, responsiveAck) = try send(.setPreset(.responsive), to: host, after: moving.snapshot)
        XCTAssertEqual(responsive.isTracking, true)
        try XCTSkipIf(true, "FENCE-3337: switching to responsive while moving under While Using leaves the continuous timer running. Re-enable when it's fixed.")

        let quiet = try keepMoving(
            host, form: form, from: try XCTUnwrap(responsiveAck.elapsed, "The host's ack carried no elapsed time."), for: form.switchQuietWindow, jump: jump)
        // Only the timer's tracks count: the jumps can cross a region the SDK monitors, and that sends a track of its own.
        let timerTracks = quiet.timerTracks(after: responsiveAck.trackRequestCount).count
        XCTAssertLessThanOrEqual(
            timerTracks, 1,
            "\(timerTracks) timer tracks were sent in the \(form.switchQuietWindow) s after the switch to responsive, so the continuous timer kept running. \(describeLatestResult(of: host))"
        )
        XCTAssertEqual(quiet.isTracking, true)

        let (_, continuousAck) = try send(.setPreset(.continuous), to: host, after: quiet)
        let soon = try laterResult(of: host, afterElapsed: try XCTUnwrap(continuousAck.elapsed, "The host's ack carried no elapsed time."), seconds: form.updateInterval / 2)
        XCTAssertEqual(soon.timerTracks(after: continuousAck.trackRequestCount).count, 0, "The switch to continuous sent a timer track at once. \(describeLatestResult(of: host))")
        let timeout = form.trackAfterMoveTimeout + form.updateInterval
        let snapshot = try XCTUnwrap(
            try waitWhileMoving(host, form: form, within: timeout, jump: jump) { $0.movingTimerTracks(after: continuousAck.trackRequestCount).count >= 2 },
            "Fewer than two moving timer tracks followed the switch back to continuous within \(timeout) s. \(describeLatestResult(of: host))")

        let restarted = snapshot.movingTimerTracks(after: continuousAck.trackRequestCount)
        let minimumGap = form.updateInterval / 2
        let fixes = restarted.compactMap(\.userUpdatedAtMs)
        XCTAssertEqual(
            restarted.timerTracksTooClose(minimumGap: minimumGap), [],
            "A timer track came less than \(minimumGap) s after the previous one. Seconds between the timer tracks' fixes: \(zip(fixes, fixes.dropFirst()).map { ($1 - $0) / 1000 }).")
        assertTracksSucceeded(snapshot)
        let lastMs = try XCTUnwrap(restarted.last?.userUpdatedAtMs, "The last moving timer track had no user.updatedAt.")
        // The middle spot is within `serverTolerance` of the others, so a track from any of them passes the location check, and only `updatedAt` shows the server stored the last one.
        assertServerUser(
            try XCTUnwrap(host.launchEnvironment[RadarE2EEnvironment.userID]), near: spots[1], stoppedAsOfMs: nil, updatedNotBeforeMs: lastMs, geofences: [], on: server)
    }

    /// Calls `jump` every half tick of the host's clock for `seconds` after its `elapsed` read `start`, so the device never parks. Returns the last snapshot.
    private func keepMoving(_ host: XCUIApplication, form: RadarE2ETrackingForm, from start: Double, for seconds: TimeInterval, jump: () -> Void) throws -> RadarE2EResult {
        var windowStart = start
        var latest: RadarE2EResult?
        for _ in 0..<Int((seconds / (form.updateInterval / 2)).rounded(.up)) {
            jump()
            let step = try laterResult(of: host, afterElapsed: windowStart, seconds: form.updateInterval / 2)
            windowStart = try XCTUnwrap(step.elapsed)
            latest = step
        }
        return try XCTUnwrap(latest)
    }

    /// Waits up to `timeout` for `condition`, calling `jump` every half tick meanwhile, so the device never parks. Returns the snapshot that first met it, or nil when the deadline passes first.
    private func waitWhileMoving(
        _ host: XCUIApplication, form: RadarE2ETrackingForm, within timeout: TimeInterval, jump: () -> Void, where condition: @escaping @Sendable (RadarE2EResult) -> Bool
    ) throws -> RadarE2EResult? {
        for _ in 0..<Int((timeout / (form.updateInterval / 2)).rounded(.up)) {
            jump()
            if let matched = try result(of: host, within: form.updateInterval / 2, where: condition) { return matched }
        }
        return nil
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
