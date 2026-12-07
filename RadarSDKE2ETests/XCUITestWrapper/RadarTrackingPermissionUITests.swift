import CoreLocation
import XCTest

private extension RadarE2EResult {
    /// The tracks whose server response the host has logged.
    var respondedTracks: [Track] { (tracks ?? []).filter { $0.statusCode != nil } }
    /// The regions the SDK's bubble geofence made.
    var bubbleRegions: [Region] { (regions ?? []).bubbles }
}

private extension [RadarE2EResult.Region] {
    var bubbles: [Element] { filter { $0.identifier.hasPrefix("radar_bubble_") } }
    /// Every region the SDK registers: its bubble, synced geofences and beacons.
    var sdkRegions: [Element] { filter { $0.identifier.hasPrefix("radar_") } }
}

/// How long the tests wait for the timer, from the interval the form tracks with.
private extension RadarE2ETrackingForm {
    /// The host's own wait for the SDK config before it starts tracking.
    static let configWait: TimeInterval = 15
    /// Slack for the launch, the fix and the round trip.
    static let margin: TimeInterval = 15

    /// `startTracking` sends nothing at once: the timer starts once the SDK config is stored, and the first track comes one tick after that.
    var firstTrackTimeout: TimeInterval { Self.configWait + updateInterval + Self.margin }
    /// Counted from launch: the config wait, then two ticks, with margin for each of the two tracks.
    var secondTrackTimeout: TimeInterval { Self.configWait + 2 * updateInterval + 2 * Self.margin }
    /// After a relaunch: one tick, plus margin for the launch, the fix and the round trip.
    var resumeTimeout: TimeInterval { updateInterval + 3 * Self.margin }
    /// Two ticks after the device moves, because the SDK skips a tick when the sync interval equals the update interval.
    var trackAfterMoveTimeout: TimeInterval { 2 * updateInterval + Self.margin }
    /// More than one interval: a timer that still ran would send a track in it.
    var quietWindow: TimeInterval { updateInterval + Self.margin }
    /// More than two ticks. A timer that ran would send a track on each, and one track is allowed from the SDK's location monitoring.
    var timerQuietWindow: TimeInterval { 2 * updateInterval + Self.margin }
}

final class RadarTrackingPermissionUITests: RadarE2EPermissionUITestCase {
    /// `RADAR_E2E_TRACKING_OPTIONS=preset` runs the SDK presets unchanged. Unset, empty or anything else runs the custom intervals.
    private static let intervals = RadarE2ETrackingIntervals(rawValue: ProcessInfo.processInfo.environment["RADAR_E2E_TRACKING_OPTIONS"] ?? "") ?? .custom
    /// A bubble that a later fix replaces is listed twice, or not at all, for a moment. Check the set again after it.
    private static let bubbleSettleWindow: TimeInterval = 10
    /// How long a slow device may take to start tracking once the permission prompts close.
    private static let trackingStartTimeout: TimeInterval = 30
    /// The host publishes about once a second.
    private static let snapshotTimeout: TimeInterval = 5
    private static let fixtureTolerance: CLLocationDistance = 100
    /// About 500 m north of the fixture.
    private static let movedLocation = CLLocation(latitude: 40.78832, longitude: -73.97536)

    override func setUpWithError() throws {
        try super.setUpWithError()
        if #unavailable(iOS 16.4) {
            throw XCTSkip("The tracking tests need XCUIDevice.shared.location, which needs iOS 16.4.")
        }
    }

    private func launchTracking(
        _ form: RadarE2ETrackingForm, request: RadarE2EPermissionRequest, answers: [PromptAnswer]
    ) throws -> XCUIApplication {
        let formJSON = try XCTUnwrap(String(data: JSONEncoder().encode(form), encoding: .utf8))
        return try launch(.startTracking, request: request, answers: answers, environment: [RadarE2EEnvironment.trackingForm: formJSON])
    }

    /// Waits for a result the host published `seconds` after `result`, by the host's own clock. A host that stopped publishing fails this wait.
    private func laterResult(of host: XCUIApplication, after earlier: RadarE2EResult, seconds: TimeInterval) throws -> RadarE2EResult {
        let target = try XCTUnwrap(earlier.elapsed, "The host published no elapsed time.") + seconds
        return try XCTUnwrap(
            try result(of: host, within: seconds + Self.snapshotTimeout) { ($0.elapsed ?? 0) >= target },
            "The host published no result \(seconds) s later within \(seconds + Self.snapshotTimeout) s.")
    }

    private func describe(_ tracks: [RadarE2EResult.Track]) -> String {
        func text(_ value: Double?) -> String { value.map { "\($0)" } ?? "missing" }
        return tracks.map {
            "\($0.source ?? "no source") at \(text($0.latitude)), \(text($0.longitude)), accuracy \(text($0.accuracy)) m, age \(text($0.updatedAtMsDiff)) ms"
        }.joined(separator: "; ")
    }

    private func distance(of track: RadarE2EResult.Track, from location: CLLocation) -> CLLocationDistance {
        guard let latitude = track.latitude, let longitude = track.longitude else { return .infinity }
        return CLLocation(latitude: latitude, longitude: longitude).distance(from: location)
    }

    /// A track the SDK rejected, even after a 200, reaches `didFail`, and remote tracking options set `failure`. Either one means the tracks prove nothing.
    /// `ERROR_LOCATION` is allowed because it sends no track: a real device can fail one location request right after a test moves its spoofed location.
    private func assertTrackedCleanly(_ result: RadarE2EResult, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(result.failures, "The host reported no failures list.", file: file, line: line)
        XCTAssertEqual((result.failures ?? []).filter { $0 != "ERROR_LOCATION" }, [], "The SDK reported a failure.", file: file, line: line)
        XCTAssertNil(result.failure, file: file, line: line)
    }

    // @TestmoId:1784
    func testStartTrackingContinuousSendsTracks() throws {
        let form = RadarE2ETrackingForm(preset: .continuous, script: .keepTracking, intervals: Self.intervals)
        let host = try launchTracking(form, request: .whenInUse, answers: [.allowWhileUsing])
        let launched = Date()

        let first = try XCTUnwrap(
            try result(of: host, within: form.firstTrackTimeout) { !$0.respondedTracks.isEmpty },
            "No track got a response within \(form.firstTrackTimeout) s.")
        // The host's clock starts before startTracking, so a track before one interval means startTracking sent one at once.
        XCTAssertGreaterThanOrEqual(
            try XCTUnwrap(first.elapsed), form.updateInterval, "A track got a response before the first \(form.updateInterval) s tick.")
        let snapshot = try XCTUnwrap(
            try result(of: host, within: launched.addingTimeInterval(form.secondTrackTimeout).timeIntervalSinceNow) {
                $0.respondedTracks.count >= 2
            },
            "A second track did not get a response within \(form.secondTrackTimeout) s of launch.")
        XCTAssertGreaterThanOrEqual(
            try XCTUnwrap(snapshot.elapsed), 2 * form.updateInterval, "Two tracks got responses sooner than two \(form.updateInterval) s ticks.")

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
        assertTrackedCleanly(snapshot)
    }

    // @TestmoId:1784
    func testTimerTrackSendsCurrentLocation() throws {
        let form = RadarE2ETrackingForm(preset: .continuous, script: .keepTracking, intervals: Self.intervals)
        let host = try launchTracking(form, request: .whenInUse, answers: [.allowWhileUsing])

        let first = try XCTUnwrap(
            try result(of: host, within: form.firstTrackTimeout) { !$0.respondedTracks.isEmpty },
            "No track got a response within \(form.firstTrackTimeout) s.")
        let respondedBeforeMove = first.respondedTracks.count
        // setUpWithError already skips below iOS 16.4. This only satisfies the compiler.
        if #available(iOS 16.4, *) {
            XCUIDevice.shared.location = XCUILocation(location: Self.movedLocation)
            addTeardownBlock { @MainActor in XCUIDevice.shared.location = XCUILocation(location: RadarE2EConfiguration.location) }
        }
        let afterMove = try XCTUnwrap(
            try result(of: host, within: form.trackAfterMoveTimeout) { $0.respondedTracks.count > respondedBeforeMove },
            "No track got a response within \(form.trackAfterMoveTimeout) s of the move.")

        assertTrackedCleanly(afterMove)
        let track = try XCTUnwrap(afterMove.respondedTracks.last)
        XCTAssertEqual(track.statusCode, 200)
        XCTAssertEqual(track.source, "BACKGROUND_LOCATION")
        XCTAssertLessThan(
            distance(of: track, from: Self.movedLocation), Self.fixtureTolerance,
            "The track after the move was at \(String(describing: track.latitude)), \(String(describing: track.longitude)), more than 100 m from the moved location.")
    }

    // @TestmoId:1794
    func testStopTrackingStopsTracks() throws {
        let form = RadarE2ETrackingForm(preset: .responsive, script: .stopAfterFirstTrack, intervals: Self.intervals)
        let host = try launchTracking(form, request: .always, answers: [.allowWhileUsing, .changeToAlwaysAllow])

        let stopped = try XCTUnwrap(
            try result(of: host, within: form.firstTrackTimeout) { $0.stoppedWith != nil },
            "stopTracking was not called within \(form.firstTrackTimeout) s: no track got a response while a region was monitored.")
        let atStop = try XCTUnwrap(stopped.stoppedWith)
        XCTAssertEqual(stopped.respondedTracks.first?.statusCode, 200)
        XCTAssertFalse(atStop.regions.bubbles.isEmpty, "No bubble geofence was monitored when stopTracking was called.")

        let later = try laterResult(of: host, after: stopped, seconds: form.quietWindow)
        XCTAssertEqual(later.isTracking, false)
        XCTAssertTrue(try XCTUnwrap(later.regions).sdkRegions.isEmpty, "A region of the SDK's was still monitored \(form.quietWindow) s after stopTracking.")
        XCTAssertEqual(later.trackRequestCount, atStop.trackRequestCount, "A track was sent within \(form.quietWindow) s after stopTracking.")
        assertTrackedCleanly(later)
    }

    // @TestmoId:1785
    func testStartTrackingResponsiveWithAlwaysSetsBubbleGeofence() throws {
        // Skipped because real devices can't be fully spoofed and fall back to their real
        // location from WiFi, Cellular, or GPS, meaning we can't validate that the bubble
        // was created at the desired spoofed location. This test can be run in a simulator.
        try XCTSkipIf(true, "Running on a real device uses the device's physical location rather than the spoofed location.")

        let form = RadarE2ETrackingForm(preset: .responsive, script: .keepTracking, intervals: Self.intervals)
        let host = try launchTracking(form, request: .always, answers: [.allowWhileUsing, .changeToAlwaysAllow])

        let bubbled = try XCTUnwrap(
            try result(of: host, within: form.firstTrackTimeout) {
                $0.respondedTracks.contains { $0.statusCode == 200 } && $0.bubbleRegions.count == 1
            },
            "No track got a 200 response, with one bubble geofence set, within \(form.firstTrackTimeout) s.")

        let snapshot = try laterResult(of: host, after: bubbled, seconds: Self.bubbleSettleWindow)
        XCTAssertEqual(snapshot.bubbleRegions.count, 1)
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
        let form = RadarE2ETrackingForm(preset: .responsive, script: .keepTracking, intervals: Self.intervals)
        let host = try launchTracking(form, request: .whenInUse, answers: [.allowWhileUsing])

        let started = try XCTUnwrap(
            try result(of: host, within: Self.trackingStartTimeout) { $0.isTracking == true },
            "Tracking did not start within \(Self.trackingStartTimeout) s.")
        let later = try laterResult(of: host, after: started, seconds: form.timerQuietWindow)
        XCTAssertLessThanOrEqual(later.trackRequestCount, 1, "More than one track was sent within \(form.timerQuietWindow) s, so a timer ran.")
        XCTAssertEqual(later.locationAuthorization, "authorizedWhenInUse")
        XCTAssertNil(later.failure)
    }

    // @TestmoId:1790
    func testTrackingResumesAfterRelaunch() throws {
        let form = RadarE2ETrackingForm(preset: .continuous, script: .keepTracking, intervals: Self.intervals)
        let host = try launchTracking(form, request: .whenInUse, answers: [.allowWhileUsing])
        _ = try XCTUnwrap(
            try result(of: host, within: form.firstTrackTimeout) { !$0.respondedTracks.isEmpty },
            "No track got a response within \(form.firstTrackTimeout) s.")

        relaunch(host)

        let resumed = try XCTUnwrap(
            try result(of: host, within: form.resumeTimeout) { $0.isTracking == true && !$0.respondedTracks.isEmpty },
            "The relaunched host did not track and get a response within \(form.resumeTimeout) s.")
        assertTrackedCleanly(resumed)
        XCTAssertEqual(resumed.isTracking, true)
        for track in resumed.respondedTracks {
            XCTAssertTrue(track.userIdMatches)
            XCTAssertEqual(track.foreground, true)
            XCTAssertEqual(track.statusCode, 200)
            XCTAssertLessThan(
                distance(of: track, from: RadarE2EConfiguration.location), Self.fixtureTolerance,
                "A track location was \(String(describing: track.latitude)), \(String(describing: track.longitude)), more than 100 m from the fixture.")
        }
    }

    // @TestmoId:2022
    func testStartTrackingAfterDontAllowFails() throws {
        let form = RadarE2ETrackingForm(preset: .continuous, script: .keepTracking, intervals: Self.intervals)
        let host = try launchTracking(form, request: .whenInUse, answers: [.dontAllow])

        let failed = try XCTUnwrap(
            try result(of: host, within: Self.trackingStartTimeout) { $0.status == "ERROR_PERMISSIONS" && $0.isTracking == false },
            "startTracking did not fail with ERROR_PERMISSIONS within \(Self.trackingStartTimeout) s.")

        let later = try laterResult(of: host, after: failed, seconds: form.quietWindow)
        XCTAssertEqual(later.trackRequestCount, 0, "A track was sent within \(form.quietWindow) s without location permission.")
        XCTAssertEqual(later.locationAuthorization, "denied")
    }
}
