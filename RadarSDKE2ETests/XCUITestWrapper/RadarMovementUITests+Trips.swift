import CoreLocation
import XCTest

private extension RadarE2EResult {
    /// The responded track that carries each arrival event of the trip `externalId`, in order, one for each event, with its position among the responded tracks.
    func arrivals(onTrip externalId: String) -> [(index: Int, track: Track)] {
        respondedTracks.enumerated().flatMap { index, track in
            (track.events ?? []).filter { $0.type == "user.arrived_at_trip_destination" && $0.tripExternalId == externalId }.map { _ in (index, track) }
        }
    }
}

extension RadarMovementUITests {
    // @TestmoId:1819
    func testTripArrivesAtItsDestinationOnceAndCompletes() throws {
        let destination = RadarE2EConfiguration.entryExit
        let server = try Self.stagingServer()
        let trip = try runTrip(to: [destination], completingWith: .completeTrip, on: server)
        assertServer("trip") {
            try server.fetchTrip(trip.externalId).mismatch(userId: trip.userID, status: "completed", destination: destination.externalId)
        }
    }

    // @TestmoId:2000
    func testTripWithSeveralDestinationsCompletesThemInOrder() throws {
        let destinations = [RadarE2EConfiguration.entryExit, RadarE2EConfiguration.overlapA]
        let server = try Self.stagingServer()
        let trip = try runTrip(to: destinations, completingWith: .completeTripLeg, on: server)
        assertServer("trip") {
            let trip = (server: try server.fetchTrip(trip.externalId), userID: trip.userID)
            return trip.server.mismatch(userId: trip.userID, status: "completed", destination: nil)
                ?? trip.server.legsMismatch(completedInOrder: destinations.map(\.externalId))
        }
    }

    // @TestmoId:1822
    func testCancelingATripStartedWithTrackingOffTurnsTrackingOff() throws {
        let form = RadarE2ETrackingForm(preset: .continuous, script: .waitForTrip, intervals: Self.intervals)
        let destination = RadarE2EConfiguration.entryExit
        let server = try Self.stagingServer()
        let host = try launchHost(form, fixtures: [destination], on: server)
        let userID = try XCTUnwrap(host.launchEnvironment[RadarE2EEnvironment.userID])
        let idle = try XCTUnwrap(
            try result(of: host, within: form.firstTrackTimeout) { $0.isTracking != nil }, "The host never started its run. \(describeLatestResult(of: host))")
        XCTAssertEqual(idle.isTracking, false, "The host tracked before the trip started.")

        let (started, startAck) = try send(.startTrip(destinations: [destination.externalId]), to: host, after: idle)
        XCTAssertEqual(started.isTracking, true, "Starting the trip did not start tracking.")
        let tracked = try XCTUnwrap(
            try result(of: host, within: form.trackAfterMoveTimeout) { $0.timerTracks(after: startAck.trackRequestCount).contains { $0.statusCode != nil } },
            "The trip's tracking sent no timer track within \(form.trackAfterMoveTimeout) s. \(describeLatestResult(of: host))")
        XCTAssertEqual(tracked.useSwiftLocationManager, true, "The run did not use the Swift location manager.")
        // The SDK ends its trip when a track response has none, and then has no trip to cancel.
        XCTAssertFalse(
            tracked.respondedTracks.contains { $0.tripExternalId == nil }, "The server answered a track without the active trip. \(describeLatestResult(of: host))")

        let (canceled, cancelAck) = try send(.cancelTrip, to: host, after: tracked)
        XCTAssertEqual(canceled.isTracking, false, "Canceling the trip did not turn tracking off.")
        let later = try laterResult(of: host, after: canceled, seconds: form.timerQuietWindow)
        XCTAssertEqual(later.isTracking, false, "Tracking came back on after the trip was canceled.")
        // One timer track may already be on its way when the trip is canceled.
        let timerTracks = later.timerTracks(after: cancelAck.trackRequestCount).count
        XCTAssertLessThanOrEqual(timerTracks, 1, "\(timerTracks) timer tracks were sent within \(form.timerQuietWindow) s after the trip was canceled, so a timer ran.")

        assertTracksSucceeded(later)
        assertServerUser(
            userID, near: RadarE2EConfiguration.location, stoppedAsOfMs: nil,
            updatedNotBeforeMs: try XCTUnwrap(later.respondedTracks.last?.userUpdatedAtMs, "The last track had no user.updatedAt."), geofences: [], on: server)
        assertServer("trip") {
            try server.fetchTrip(RadarE2EConfiguration.tripExternalId(userID: userID)).mismatch(userId: userID, status: "canceled", destination: destination.externalId)
        }
    }

    /// Starts a trip to `destinations` while `continuous` tracks. Walks into each in turn, waits for its arrival event, and sends `command`.
    /// Then checks that each destination was arrived at exactly once, on a track inside it, that tracking stayed on, and that the server has the user inside the last one.
    private func runTrip(
        to destinations: [RadarE2EGeofenceSpec], completingWith command: RadarE2ECommand, on server: RadarE2EServer
    ) throws -> (externalId: String, userID: String) {
        let form = RadarE2ETrackingForm(preset: .continuous, script: .keepTracking, intervals: Self.intervals)
        let (host, first) = try launchJourney(form, fixtures: destinations, on: server)
        let userID = try XCTUnwrap(host.launchEnvironment[RadarE2EEnvironment.userID])
        let externalId = RadarE2EConfiguration.tripExternalId(userID: userID)
        let timeout = form.trackAfterMoveTimeout + form.updateInterval

        var snapshot = try send(.startTrip(destinations: destinations.map(\.externalId)), to: host, after: first).snapshot
        if destinations.count > 1 {
            assertServer("trip") {
                let legs = try server.fetchTrip(externalId).legs ?? []
                return legs.count == destinations.count
                    ? nil : "Staging fixtures missing: the trip has \(legs.count) legs, not \(destinations.count). Turn on multiple-destination trips for the project."
            }
        }
        for (visited, destination) in destinations.enumerated() {
            snapshot = try jumpAndWalk(host, from: snapshot, through: destination.entryCrossing(margin: Self.crossingMargin))
            // One more track after the arrival, so a duplicate shows before the count.
            snapshot = try XCTUnwrap(
                try result(of: host, within: timeout) { result in
                    let arrivals = result.arrivals(onTrip: externalId)
                    return arrivals.count > visited && result.respondedTracks.count > arrivals[visited].index + 1
                },
                "No track carried the trip's arrival at \(destination.externalId) and was followed by a later one within \(timeout) s. \(describeLatestResult(of: host))")
            snapshot = try send(command, to: host, after: snapshot).snapshot
        }
        let completedAt = snapshot.respondedTracks.count
        snapshot = try XCTUnwrap(
            try result(of: host, within: form.trackAfterMoveTimeout) { $0.respondedTracks.dropFirst(completedAt).contains { $0.source == "BACKGROUND_LOCATION" } },
            "No timer track followed the end of the trip within \(form.trackAfterMoveTimeout) s. \(describeLatestResult(of: host))")

        let arrivals = snapshot.arrivals(onTrip: externalId)
        XCTAssertEqual(arrivals.count, destinations.count, "The trip had \(arrivals.count) arrival events for \(destinations.count) destinations.")
        for (arrival, destination) in zip(arrivals, destinations) {
            XCTAssertLessThanOrEqual(arrival.track.distance(from: destination.center), destination.radius, "The arrival at \(destination.externalId) came on a track outside it.")
        }
        XCTAssertEqual(snapshot.isTracking, true, "Tracking was on before the trip, but not after it.")
        assertTracksSucceeded(snapshot)
        let last = try XCTUnwrap(destinations.last)
        assertServerUser(
            userID, near: last.entryCrossing(margin: Self.crossingMargin)[1], stoppedAsOfMs: nil,
            updatedNotBeforeMs: try XCTUnwrap(snapshot.respondedTracks.last?.userUpdatedAtMs, "The last track had no user.updatedAt."), geofences: [last.externalId], on: server)
        return (externalId, userID)
    }
}
