import CoreLocation
import XCTest

private extension RadarE2EResult {
    /// The regions the SDK's bubble geofence made.
    var bubbleRegions: [Region] { (regions ?? []).bubbles }

    /// The first timer track with a 200 response within `tolerance` of `location`, among the responded ones after the first `count`. A response to an earlier fix, still in flight when the device moved, isn't one, nor is a geofence track.
    func firstRespondedTrack(after count: Int, near location: CLLocation, within tolerance: CLLocationDistance) -> Track? {
        respondedTracks.dropFirst(count).first {
            $0.statusCode == 200 && $0.source == "BACKGROUND_LOCATION" && $0.distance(from: location) < tolerance
        }
    }
}

private extension [RadarE2EResult.Region] {
    var bubbles: [Element] { filter { $0.identifier.hasPrefix("radar_bubble_") } }
    /// Every region the SDK registers: its bubble, synced geofences and beacons.
    var sdkRegions: [Element] { filter { $0.identifier.hasPrefix("radar_") } }
}

private extension RadarE2ETrackingForm {
    /// Counted from launch, so it holds the first track's wait plus one more tick and the second round trip.
    var secondTrackTimeout: TimeInterval { firstTrackTimeout + updateInterval + Self.margin }
    /// The relaunched timer can lose a tick to a failed fix too, and the launch and the round trip add their own margin.
    var resumeTimeout: TimeInterval { 2 * updateInterval + 3 * Self.margin }
    /// More than one interval: a timer that still ran would send a track in it.
    var quietWindow: TimeInterval { updateInterval + Self.margin }
    /// More than three ticks: a timer that ran would still send two tracks after one failed fix, and one track is allowed from the SDK's location monitoring.
    var timerQuietWindow: TimeInterval { 3 * updateInterval + Self.margin }
}

final class RadarTrackingPermissionUITests: RadarE2EPermissionUITestCase {
    private static let continuousForm = RadarE2ETrackingForm(preset: .continuous, script: .keepTracking, intervals: intervals)
    private static let responsiveForm = RadarE2ETrackingForm(preset: .responsive, script: .keepTracking, intervals: intervals)
    /// A bubble that a later fix replaces is listed twice, or not at all, for a moment.
    private static let bubbleSettleWindow: TimeInterval = 10
    /// A track queued before `stopTracking` logs its request once the one ahead of it releases the API semaphore, after that response and the SDK's 1 s pause.
    private static let stopSettleWindow: TimeInterval = 3
    /// How long a slow device may take to start tracking once the permission prompts close.
    private static let trackingStartTimeout: TimeInterval = 30
    private nonisolated static let fixtureTolerance: CLLocationDistance = 100
    /// About 250 m north of the fixture: more than twice `fixtureTolerance`, and well inside locationd's 500 m significant-location change, so the move never replaces the fix later responsive tests start from.
    private nonisolated static let movedLocation = CLLocation(latitude: 40.78607, longitude: -73.97536)

    override func setUpWithError() throws {
        try super.setUpWithError()
        if #unavailable(iOS 16.4) {
            throw XCTSkip("The tracking tests need XCUIDevice.shared.location, which needs iOS 16.4.")
        }
    }

    private func describe(_ tracks: [RadarE2EResult.Track]) -> String {
        func text(_ value: Double?) -> String { value.map { "\($0)" } ?? "missing" }
        return tracks.map {
            "\($0.source ?? "no source") at \(text($0.latitude)), \(text($0.longitude)), accuracy \(text($0.accuracy)) m, age \(text($0.updatedAtMsDiff)) ms"
        }.joined(separator: "; ")
    }

    // @TestmoId:1784
    func testStartTrackingContinuousSendsTracks() throws {
        let form = Self.continuousForm
        let host = try launchTracking(form, request: .whenInUse, answers: [.allowWhileUsing])
        let launched = Date()

        let first = try XCTUnwrap(
            try result(of: host, within: form.firstTrackTimeout) { !$0.respondedTracks.isEmpty },
            "No track got a response within \(form.firstTrackTimeout) s. \(describeLatestResult(of: host))")
        // The host's clock starts at startTracking, so a track before one interval means startTracking sent one at once.
        XCTAssertGreaterThanOrEqual(
            try XCTUnwrap(first.elapsed), form.updateInterval, "A track got a response before the first \(form.updateInterval) s tick.")
        let snapshot = try XCTUnwrap(
            try result(of: host, within: launched.addingTimeInterval(form.secondTrackTimeout).timeIntervalSinceNow) {
                $0.respondedTracks.count >= 2
            },
            "A second track did not get a response within \(form.secondTrackTimeout) s of launch. \(describeLatestResult(of: host))")
        XCTAssertGreaterThanOrEqual(
            try XCTUnwrap(snapshot.elapsed), 2 * form.updateInterval, "Two tracks got responses sooner than two \(form.updateInterval) s ticks.")

        let respondedTracks = snapshot.respondedTracks
        for track in respondedTracks {
            XCTAssertTrue(track.userIdMatches)
            XCTAssertEqual(track.foreground, true)
            XCTAssertEqual(track.source, "BACKGROUND_LOCATION")
            XCTAssertEqual(track.statusCode, 200)
            XCTAssertLessThan(
                track.distance(from: RadarE2EConfiguration.location), Self.fixtureTolerance,
                "A track location was \(String(describing: track.latitude)), \(String(describing: track.longitude)), more than 100 m from the fixture.")
        }
        XCTAssertEqual(snapshot.isTracking, true)
        assertTrackedCleanly(snapshot)

        let respondedBeforeMove = respondedTracks.count
        // setUpWithError already skips below iOS 16.4. This only satisfies the compiler.
        if #available(iOS 16.4, *) {
            XCUIDevice.shared.location = XCUILocation(location: Self.movedLocation)
            addTeardownBlock { @MainActor in XCUIDevice.shared.location = XCUILocation(location: RadarE2EConfiguration.location) }
        }
        let afterMove = try XCTUnwrap(
            try result(of: host, within: form.trackAfterMoveTimeout) {
                $0.firstRespondedTrack(after: respondedBeforeMove, near: Self.movedLocation, within: Self.fixtureTolerance) != nil
            },
            """
            No timer track within \(Self.fixtureTolerance) m of the moved location got a 200 response within \(form.trackAfterMoveTimeout) s of the move. \
            \(describeLatestResult(of: host))
            """)

        assertTrackedCleanly(afterMove)
        let track = try XCTUnwrap(
            afterMove.firstRespondedTrack(after: respondedBeforeMove, near: Self.movedLocation, within: Self.fixtureTolerance))
        XCTAssertTrue(track.userIdMatches)
        XCTAssertEqual(track.foreground, true)
        XCTAssertEqual(track.statusCode, 200)
        XCTAssertEqual(track.source, "BACKGROUND_LOCATION")
    }

    // @TestmoId:1794
    func testStopTrackingStopsTracks() throws {
        let form = RadarE2ETrackingForm(preset: .responsive, script: .stopAfterFirstTrack, intervals: Self.intervals)
        let host = try launchTracking(form, request: .always, answers: [.allowWhileUsing, .changeToAlwaysAllow])

        let stopped = try XCTUnwrap(
            try result(of: host, within: form.firstTrackTimeout) { $0.regionsAtStop != nil },
            """
            stopTracking was not called within \(form.firstTrackTimeout) s: no track got a response while a region was monitored. \
            \(describeLatestResult(of: host))
            """)
        let regionsAtStop = try XCTUnwrap(stopped.regionsAtStop)
        XCTAssertEqual(stopped.respondedTracks.first?.statusCode, 200)
        XCTAssertFalse(regionsAtStop.bubbles.isEmpty, "No bubble geofence was monitored when stopTracking was called.")

        let settled = try laterResult(of: host, after: stopped, seconds: Self.stopSettleWindow)
        let later = try laterResult(of: host, after: settled, seconds: form.quietWindow)
        XCTAssertEqual(later.isTracking, false)
        XCTAssertTrue(try XCTUnwrap(later.regions).sdkRegions.isEmpty, "A region of the SDK's was still monitored \(form.quietWindow) s after stopTracking settled.")
        XCTAssertEqual(later.trackRequestCount, settled.trackRequestCount, "A track was sent within \(form.quietWindow) s after stopTracking settled.")
        assertTrackedCleanly(later)
    }

    // @TestmoId:1785
    func testStartTrackingResponsiveWithAlwaysSetsBubbleGeofence() throws {
        // Skipped on real devices because they can't be fully spoofed and fall back to their real
        // location from WiFi, Cellular, or GPS, meaning we can't validate that the bubble
        // was created at the desired spoofed location. It runs on the simulator.
        #if !targetEnvironment(simulator)
            try XCTSkipIf(true, "Running on a real device uses the device's physical location rather than the spoofed location.")
        #endif

        let form = Self.responsiveForm
        let host = try launchTracking(form, request: .always, answers: [.allowWhileUsing, .changeToAlwaysAllow])

        let bubbled = try XCTUnwrap(
            try result(of: host, within: form.firstTrackTimeout) {
                $0.respondedTracks.contains { $0.statusCode == 200 } && $0.bubbleRegions.count == 1
            },
            "No track got a 200 response, with one bubble geofence set, within \(form.firstTrackTimeout) s. \(describeLatestResult(of: host))")

        let settledAt = try XCTUnwrap(bubbled.elapsed, "The host published no elapsed time.") + Self.bubbleSettleWindow
        let settleTimeout = Self.bubbleSettleWindow + form.updateInterval + Self.snapshotTimeout
        let snapshot = try XCTUnwrap(
            try result(of: host, within: settleTimeout) { ($0.elapsed ?? 0) >= settledAt && $0.bubbleRegions.count == 1 },
            """
            No snapshot with one bubble geofence came \(Self.bubbleSettleWindow) s after the first one, within \(settleTimeout) s. \
            \(describeLatestResult(of: host))
            """)
        let bubble = try XCTUnwrap(snapshot.bubbleRegions.first)
        XCTAssertEqual(bubble.radius, 100)
        let center = CLLocation(latitude: try XCTUnwrap(bubble.latitude), longitude: try XCTUnwrap(bubble.longitude))
        XCTAssertLessThan(
            center.distance(from: RadarE2EConfiguration.location), Self.fixtureTolerance,
            """
            The bubble geofence was centered at \(center.coordinate.latitude), \(center.coordinate.longitude), more than 100 m from the fixture. \
            Tracks: \(describe(snapshot.tracks ?? []))
            """)
        XCTAssertEqual(snapshot.locationAuthorization, "authorizedAlways")
        assertTrackedCleanly(snapshot)
    }

    // @TestmoId:1785
    func testStartTrackingResponsiveWhileInUseStartsNoUpdates() throws {
        let form = Self.responsiveForm
        let host = try launchTracking(form, request: .whenInUse, answers: [.allowWhileUsing])

        let started = try XCTUnwrap(
            try result(of: host, within: Self.trackingStartTimeout) { $0.isTracking == true },
            "Tracking did not start within \(Self.trackingStartTimeout) s. \(describeLatestResult(of: host))")
        let later = try laterResult(of: host, after: started, seconds: form.timerQuietWindow)
        XCTAssertLessThanOrEqual(later.trackRequestCount, 1, "More than one track was sent within \(form.timerQuietWindow) s, so a timer ran.")
        XCTAssertEqual(later.locationAuthorization, "authorizedWhenInUse")
        XCTAssertNil(later.failure)
    }

    // @TestmoId:1790
    func testTrackingResumesAfterRelaunch() throws {
        let form = Self.continuousForm
        let host = try launchTracking(form, request: .whenInUse, answers: [.allowWhileUsing])
        _ = try XCTUnwrap(
            try result(of: host, within: form.firstTrackTimeout) { !$0.respondedTracks.isEmpty },
            "No track got a response within \(form.firstTrackTimeout) s. \(describeLatestResult(of: host))")

        relaunch(host)

        let resumed = try XCTUnwrap(
            try result(of: host, within: form.resumeTimeout) { $0.isTracking == true && !$0.respondedTracks.isEmpty },
            "The relaunched host did not track and get a response within \(form.resumeTimeout) s. \(describeLatestResult(of: host))")
        assertTrackedCleanly(resumed)
        XCTAssertEqual(resumed.isTracking, true)
        for track in resumed.respondedTracks {
            XCTAssertTrue(track.userIdMatches)
            XCTAssertEqual(track.foreground, true)
            XCTAssertEqual(track.statusCode, 200)
            XCTAssertLessThan(
                track.distance(from: RadarE2EConfiguration.location), Self.fixtureTolerance,
                "A track location was \(String(describing: track.latitude)), \(String(describing: track.longitude)), more than 100 m from the fixture.")
        }
    }

    // @TestmoId:2022
    func testStartTrackingAfterDontAllowFails() throws {
        let form = Self.continuousForm
        let host = try launchTracking(form, request: .whenInUse, answers: [.dontAllow])

        let failed = try XCTUnwrap(
            try result(of: host, within: Self.trackingStartTimeout) { $0.status == "ERROR_PERMISSIONS" && $0.isTracking == false },
            "startTracking did not fail with ERROR_PERMISSIONS within \(Self.trackingStartTimeout) s. \(describeLatestResult(of: host))")

        let later = try laterResult(of: host, after: failed, seconds: form.quietWindow)
        XCTAssertEqual(later.trackRequestCount, 0, "A track was sent within \(form.quietWindow) s without location permission.")
        XCTAssertEqual(later.locationAuthorization, "denied")
    }
}
