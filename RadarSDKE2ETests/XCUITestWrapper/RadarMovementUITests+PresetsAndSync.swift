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

extension RadarMovementUITests {
    // @TestmoId:1791
    func testNearbySyncMonitorsTheMovementGeofencesWithinOneKilometre() throws {
        let form = RadarE2ETrackingForm(preset: .continuous, script: .keepTracking, intervals: Self.intervals)
        let server = try Self.stagingServer()
        let (host, first) = try launchJourney(
            form, fixtures: RadarE2EConfiguration.movementGeofences, on: server, request: .always, answers: [.allowWhileUsing, .changeToAlwaysAllow])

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
