import CoreLocation
import XCTest

private extension CLLocation {
    /// The point `fraction` of the way to `other` on a straight line. Exact enough for the 100 m or so between waypoints.
    func interpolated(to other: CLLocation, fraction: Double) -> CLLocation {
        CLLocation(
            latitude: coordinate.latitude + (other.coordinate.latitude - coordinate.latitude) * fraction,
            longitude: coordinate.longitude + (other.coordinate.longitude - coordinate.longitude) * fraction)
    }
}

/// A geofence event a hold waits for.
private struct GeofenceEvent: Sendable {
    let type: String
    let externalId: String

    var description: String { "\(type) \(externalId)" }
}

private extension RadarE2EResult {
    /// Every geofence event in the responded tracks, in order, as `type externalId`.
    var geofenceEvents: [String] {
        respondedTracks.flatMap { $0.events ?? [] }.compactMap { event in
            event.geofenceExternalId.map { "\(event.type ?? "no type") \($0)" }
        }
    }

    /// The position among the responded tracks of each track that carries `event`, one for each such event.
    func trackIndexes(of event: GeofenceEvent) -> [Int] {
        respondedTracks.enumerated().flatMap { index, track in
            (track.events ?? []).filter { $0.type == event.type && $0.geofenceExternalId == event.externalId }.map { _ in index }
        }
    }

    /// The position among the responded tracks of the first track at or after the `count`th that is within `tolerance` of `location`, and whose request and response both report `stopped` as given.
    /// A track whose request params weren't logged never matches.
    func trackIndex(after count: Int, near location: CLLocation, within tolerance: CLLocationDistance, stopped: Bool) -> Int? {
        respondedTracks.enumerated().first { index, track in
            index >= count && track.distance(from: location) <= tolerance && track.requestStopped == stopped && track.stopped == stopped
        }?.offset
    }

    /// The position of the last of the first tracks to carry each of `events`, or nil while one hasn't come yet.
    func trackIndex(carryingAll events: [GeofenceEvent]) -> Int? {
        let firsts = events.map { trackIndexes(of: $0).first }
        return firsts.contains { $0 == nil } ? nil : firsts.compactMap { $0 }.max()
    }
}

private extension RadarE2ETrackingForm {
    /// The stop comes `stopDuration` after the last move, on the next tick; a failed fix costs another.
    var stopTimeout: TimeInterval { stopDuration + 2 * updateInterval + Self.margin }
}

/// The last thing a poll saw. XCTest evaluates the poll's predicate off the main actor, so a lock guards it.
private final class LastSeen: @unchecked Sendable {
    private let lock = NSLock()
    private var stored = "nothing"

    var text: String {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }

    func keep(_ text: String) {
        lock.lock()
        defer { lock.unlock() }
        stored = text
    }
}

/// Journeys that move the device along a route. They run only on the simulator, against staging, because they read the staging project's geofences with its secret key.
final class RadarMovementUITests: RadarE2EPermissionUITestCase {
    /// The device parks inside or outside the edge at the end of each crossing, so the pace only has to keep the steps in order.
    private nonisolated static let speed: CLLocationSpeed = 20
    private nonisolated static let stepMeters: CLLocationDistance = 50
    /// How long the server may take to show the user a track just answered, as a replica can lag.
    nonisolated static let serverLagTimeout: TimeInterval = 10
    private nonisolated static let serverTolerance: CLLocationDistance = 100
    /// How far each side of a geofence's edge a crossing starts and ends.
    nonisolated static let crossingMargin: CLLocationDistance = 50
    nonisolated static let entered = "user.entered_geofence"
    private nonisolated static let exited = "user.exited_geofence"
    private nonisolated static let dwelled = "user.dwelled_in_geofence"
    /// How close a track must be to a stop point. The two stop points are 120 m apart, so a track at one never counts for the other.
    nonisolated static let stopTolerance: CLLocationDistance = 25
    private nonisolated static let secretKeyPrefix = "prj_test_sk_"
    /// locationd ignores a significant-location change within about 30 s of its last one (seen in simulator logs), and responsive tracking starts from that last one.
    private nonisolated static let significantChangeInterval: TimeInterval = 35
    /// The `systemUptime` at which `setDeviceLocation` last moved the device in this test. Nil until it does.
    private static var movedAt: TimeInterval?

    override func setUpWithError() throws {
        try super.setUpWithError()
        Self.movedAt = nil
        if #unavailable(iOS 16.4) {
            throw XCTSkip("The movement tests need XCUIDevice.shared.location, which needs iOS 16.4.")
        }
        #if !targetEnvironment(simulator)
            try XCTSkipIf(true, "A real device uses its physical location, not the route the test sets, so these tests run on the simulator.")
        #endif
        _ = try Self.stagingServer()
    }

    /// Skips unless the base URL is a staging host, because the movement geofences exist only on the staging test project.
    /// On staging a base URL that isn't https, or a missing or malformed secret key, fails: a secret nobody configured turns the lane red instead of passing silently, and the key never goes out in cleartext.
    nonisolated static func stagingServer() throws -> RadarE2EServer {
        let environment = ProcessInfo.processInfo.environment
        guard let baseURL = environment["RADAR_E2E_BASE_URL"].flatMap(URL.init(string:)), baseURL.host?.hasSuffix(".radar-staging.com") == true else {
            throw XCTSkip("The movement geofences exist only on the staging test project, so these tests run only against staging.")
        }
        let secureURL = try XCTUnwrap(baseURL.scheme == "https" ? baseURL : nil, "The staging base URL must use https, because the secret key goes in a request header.")
        let secretKey = try XCTUnwrap(
            environment["RADAR_E2E_SECRET_KEY"].flatMap { $0.hasPrefix(secretKeyPrefix) && $0.count > secretKeyPrefix.count ? $0 : nil },
            "Set RADAR_E2E_SECRET_KEY to the staging test project's secret key.")
        return RadarE2EServer(baseURL: secureURL, secretKey: secretKey)
    }

    static func setDeviceLocation(_ location: CLLocation) {
        movedAt = ProcessInfo.processInfo.systemUptime
        // setUpWithError already skips below iOS 16.4. This only satisfies the compiler.
        if #available(iOS 16.4, *) {
            XCUIDevice.shared.location = XCUILocation(location: location)
        }
    }

    /// Where the device stands after each step along `waypoints`, with that step's length. The steps of a segment are equal and at most `stepMeters`.
    private nonisolated static func steps(through waypoints: [CLLocation]) -> [(location: CLLocation, meters: CLLocationDistance)] {
        zip(waypoints, waypoints.dropFirst()).flatMap { start, end in
            let count = max(1, Int((start.distance(from: end) / stepMeters).rounded(.up)))
            return (1...count).map { (start.interpolated(to: end, fraction: Double($0) / Double(count)), start.distance(from: end) / Double(count)) }
        }
    }

    /// Walks the device along the straight segments between `waypoints` at `speed`, starting from the first one, where it already is.
    /// Each step waits until the host's own clock has advanced by the step's length over the speed, so a host that stopped publishing fails the walk. Returns the last snapshot.
    private func walk(_ host: XCUIApplication, from snapshot: RadarE2EResult, through waypoints: [CLLocation]) throws -> RadarE2EResult {
        var latest = snapshot
        for step in Self.steps(through: waypoints) {
            latest = try laterResult(of: host, after: latest, seconds: step.meters / Self.speed)
            Self.setDeviceLocation(step.location)
        }
        return latest
    }

    /// Jumps the device to the first of `waypoints`, then walks it through the rest, so a test reaches a geofence's edge without walking all the way to it.
    func jumpAndWalk(_ host: XCUIApplication, from snapshot: RadarE2EResult, through waypoints: [CLLocation]) throws -> RadarE2EResult {
        Self.setDeviceLocation(waypoints[0])
        return try walk(host, from: snapshot, through: waypoints)
    }

    private func describeGeofenceEvents(of host: XCUIApplication) -> String {
        guard let latest = try? result(of: host, within: Self.snapshotTimeout, where: { _ in true }) else { return "none read" }
        return latest.geofenceEvents.isEmpty ? "none" : latest.geofenceEvents.joined(separator: ", ")
    }

    /// Waits until the responded tracks carry each of `events` and a later track follows them, so a duplicate event would show before the route moves on.
    /// With `inside`, that later track must also list each of those geofences among the user's. With `near`, it must also be within `serverTolerance` of that location, so a track sent mid-walk doesn't end the hold.
    private func hold(
        _ host: XCUIApplication, form: RadarE2ETrackingForm, for events: [GeofenceEvent], inside: Set<String> = [], near location: CLLocation? = nil
    ) throws -> RadarE2EResult {
        let timeout = form.trackAfterMoveTimeout + form.updateInterval
        return try XCTUnwrap(
            try result(of: host, within: timeout) { result in
                guard let last = result.trackIndex(carryingAll: events) else { return false }
                return result.respondedTracks.dropFirst(last + 1).contains { track in
                    inside.isSubset(of: track.geofences ?? []) && (location.map { track.distance(from: $0) < Self.serverTolerance } ?? true)
                }
            },
            """
            No track carried \(events.map(\.description)) and was followed by a later track\(inside.isEmpty ? "" : " inside \(inside.sorted())")\(location == nil ? "" : " within \(Self.serverTolerance) m of the walk's end") within \(timeout) s. \
            Geofence events seen so far: \(describeGeofenceEvents(of: host)). \(describeLatestResult(of: host))
            """)
    }

    /// Waits for a responded track after the first `count` of them that is within `stopTolerance` of `location`, and whose request and response both report `stopped` as given.
    /// Returns the snapshot that first showed it, and its position among the responded tracks.
    func waitForTrack(
        _ host: XCUIApplication, after count: Int, near location: CLLocation, stopped: Bool, within timeout: TimeInterval
    ) throws -> (snapshot: RadarE2EResult, index: Int) {
        let snapshot = try XCTUnwrap(
            try result(of: host, within: timeout) { $0.trackIndex(after: count, near: location, within: Self.stopTolerance, stopped: stopped) != nil },
            """
            No track after the first \(count) came within \(Self.stopTolerance) m of the stop with stopped \(stopped) in both request and response within \(timeout) s. \
            Geofence events seen so far: \(describeGeofenceEvents(of: host)). \(describeLatestResult(of: host))
            """)
        let index = try XCTUnwrap(snapshot.trackIndex(after: count, near: location, within: Self.stopTolerance, stopped: stopped))
        return (snapshot, index)
    }

    /// Fails with the first `Staging fixtures missing:` message, before the device moves.
    private func checkFixtures(_ specs: [RadarE2EGeofenceSpec], on server: RadarE2EServer) throws {
        for spec in specs {
            if let mismatch = try server.fixtureMismatch(spec, tag: RadarE2EConfiguration.movementTag) {
                XCTFail(mismatch)
                return
            }
        }
    }

    /// Checks `fixtures`, then launches the form behind the prompts `answers` answer for `request`.
    /// Puts the device back at the fixture when the test ends. If the test moved it, no sooner than `significantChangeInterval` after the last move, so the return counts as a significant change.
    /// Otherwise a later test's responsive tracking would start from a spot this journey left.
    func launchHost(
        _ form: RadarE2ETrackingForm, fixtures: [RadarE2EGeofenceSpec], on server: RadarE2EServer,
        request: RadarE2EPermissionRequest = .whenInUse, answers: [PromptAnswer] = [.allowWhileUsing]
    ) throws -> XCUIApplication {
        try checkFixtures(fixtures, on: server)
        addTeardownBlock { @MainActor in
            if let movedAt = Self.movedAt {
                // No signal shows locationd's significant-change state, so wait on the clock.
                let returnAt = movedAt + Self.significantChangeInterval
                let returnDue = NSPredicate { _, _ in ProcessInfo.processInfo.systemUptime >= returnAt }
                _ = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: returnDue, object: nil)], timeout: Self.significantChangeInterval)
            }
            Self.setDeviceLocation(RadarE2EConfiguration.location)
        }
        return try launchTracking(form, request: request, answers: answers)
    }

    /// `launchHost`, then waits for the first responded track, which must come from the Swift location manager.
    func launchJourney(
        _ form: RadarE2ETrackingForm, fixtures: [RadarE2EGeofenceSpec], on server: RadarE2EServer,
        request: RadarE2EPermissionRequest = .whenInUse, answers: [PromptAnswer] = [.allowWhileUsing]
    ) throws -> (host: XCUIApplication, first: RadarE2EResult) {
        let host = try launchHost(form, fixtures: fixtures, on: server, request: request, answers: answers)
        let first = try XCTUnwrap(
            try result(of: host, within: form.firstTrackTimeout) { !$0.respondedTracks.isEmpty },
            "No track got a response within \(form.firstTrackTimeout) s. \(describeLatestResult(of: host))")
        XCTAssertEqual(first.useSwiftLocationManager, true, "The run did not use the Swift location manager.")
        return (host, first)
    }

    /// Fails unless the SDK reported nothing but `ERROR_LOCATION`, and every responded track has status 200 and this run's user ID, and was sent in the foreground, or in the background when `eventsInForeground` is false, when it carried a geofence event.
    func assertTracksSucceeded(_ snapshot: RadarE2EResult, eventsInForeground: Bool = true) {
        assertTrackedCleanly(snapshot)
        for track in snapshot.respondedTracks {
            XCTAssertEqual(track.statusCode, 200)
            XCTAssertTrue(track.userIdMatches)
            if (track.events ?? []).contains(where: { $0.geofenceExternalId != nil }) {
                XCTAssertEqual(track.foreground, eventsInForeground, "A track that carried a geofence event had the wrong foreground flag.")
            }
        }
    }

    /// The dwell comes on the first track whose `user.updatedAt` is more than the geofence's `dwellThreshold` after the entry track's: the server's own clock, which it measures dwell on.
    private func assertDwellLandsOnFirstTrackAfterThreshold(
        of spec: RadarE2EGeofenceSpec, in tracks: [RadarE2EResult.Track], entryIndex: Int, dwellIndex: Int
    ) throws {
        let thresholdMs = Int((try XCTUnwrap(spec.dwellThreshold) * 60_000).rounded())
        let entryMs = try XCTUnwrap(tracks[entryIndex].userUpdatedAtMs, "The track that entered \(spec.externalId) had no user.updatedAt.")
        let offsets = try ((entryIndex + 1)...dwellIndex).map { index in
            try XCTUnwrap(tracks[index].userUpdatedAtMs, "Track \(index) had no user.updatedAt.") - entryMs
        }
        let firstPast = offsets.firstIndex { $0 > thresholdMs }.map { $0 + entryIndex + 1 }
        XCTAssertEqual(
            firstPast, dwellIndex,
            "The dwell came on track \(dwellIndex), but the first track more than \(thresholdMs) ms after the entry's was \(firstPast.map(String.init) ?? "none"). Milliseconds after the entry on each track up to the dwell: \(offsets)."
        )
    }

    /// Polls the server's user until it is `userId`, near `location`, and in exactly `geofences` of the movement geofences, because the server can lag the tracks it answered.
    /// With `stoppedAsOfMs`, a track's `user.updatedAt`, the user must also be stopped and updated no earlier than that, so a replica that hasn't seen the track can't pass.
    /// With `updatedNotBeforeMs` instead, the user must be updated no earlier than that, stopped or not.
    /// With `sources`, the user's last track must have come from one of them. `timeout` covers only the server's lag by default: a journey the host can't report on allows for the track itself too.
    func assertServerUser(
        _ userId: String, near location: CLLocation, stoppedAsOfMs: Int?, updatedNotBeforeMs: Int? = nil, sources: Set<String>? = nil, geofences: Set<String>,
        within timeout: TimeInterval = serverLagTimeout, on server: RadarE2EServer
    ) {
        assertServer("user", within: timeout) {
            let user = try server.fetchUser(userId)
            return user.mismatch(
                userId: userId, near: location, within: Self.serverTolerance, stopped: stoppedAsOfMs == nil ? nil : true, sources: sources, geofences: geofences)
                ?? (stoppedAsOfMs ?? updatedNotBeforeMs).flatMap(user.staleness(notBeforeMs:))
        }
    }

    /// Polls `mismatch` until it returns nil, and fails with what it last returned or threw when `timeout` passes first. `name` says what it reads.
    func assertServer(_ name: String, within timeout: TimeInterval = serverLagTimeout, mismatch: @escaping () throws -> String?) {
        let seen = LastSeen()
        let matches = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                do {
                    let mismatch = try mismatch()
                    seen.keep(mismatch ?? "no mismatch")
                    return mismatch == nil
                } catch {
                    seen.keep(error.localizedDescription)
                    return false
                }
            }, object: nil)
        if XCTWaiter.wait(for: [matches], timeout: timeout) != .completed {
            XCTFail("The server's \(name) did not match within \(timeout) s. Last check: \(seen.text)")
        }
    }

    // @TestmoId:2046
    func testForegroundRouteEntersAndExitsEachGeofenceOnce() throws {
        let form = RadarE2ETrackingForm(preset: .continuous, script: .keepTracking, intervals: Self.intervals)
        let geofences = [RadarE2EConfiguration.entryExit, RadarE2EConfiguration.overlapA, RadarE2EConfiguration.overlapB]
        let server = try Self.stagingServer()
        let (host, first) = try launchJourney(form, fixtures: geofences, on: server)

        let entryExit = RadarE2EConfiguration.entryExit
        let overlap = [RadarE2EConfiguration.overlapA, RadarE2EConfiguration.overlapB]
        let margin = Self.crossingMargin
        let end = overlap[1].exitCrossing(margin: margin)[1]
        func event(_ type: String, _ spec: RadarE2EGeofenceSpec) -> GeofenceEvent { GeofenceEvent(type: type, externalId: spec.externalId) }

        // The device jumps to just outside or inside an edge and walks across it, so each crossing is walked and none is skipped.
        var snapshot = try jumpAndWalk(host, from: first, through: entryExit.entryCrossing(margin: margin))
        snapshot = try hold(host, form: form, for: [event(Self.entered, entryExit)])
        snapshot = try jumpAndWalk(host, from: snapshot, through: entryExit.exitCrossing(margin: margin))
        snapshot = try hold(host, form: form, for: [event(Self.exited, entryExit)])
        // Hold after the first overlap crossing too, so its event is seen before the device moves on to the second.
        snapshot = try jumpAndWalk(host, from: snapshot, through: overlap[0].entryCrossing(margin: margin))
        snapshot = try hold(host, form: form, for: [event(Self.entered, overlap[0])], inside: [overlap[0].externalId])
        snapshot = try jumpAndWalk(host, from: snapshot, through: overlap[1].entryCrossing(margin: margin))
        snapshot = try hold(host, form: form, for: overlap.map { event(Self.entered, $0) }, inside: Set(overlap.map(\.externalId)))
        snapshot = try jumpAndWalk(host, from: snapshot, through: overlap[0].exitCrossing(margin: margin))
        snapshot = try hold(host, form: form, for: [event(Self.exited, overlap[0])])
        snapshot = try jumpAndWalk(host, from: snapshot, through: overlap[1].exitCrossing(margin: margin))
        snapshot = try hold(host, form: form, for: overlap.map { event(Self.exited, $0) }, near: end)

        for spec in geofences {
            let entries = snapshot.trackIndexes(of: event(Self.entered, spec))
            let exits = snapshot.trackIndexes(of: event(Self.exited, spec))
            let seen = "Geofence events: \(snapshot.geofenceEvents)."
            XCTAssertEqual(entries.count, 1, "\(spec.externalId) was entered \(entries.count) times. \(seen)")
            XCTAssertEqual(exits.count, 1, "\(spec.externalId) was exited \(exits.count) times. \(seen)")
            XCTAssertLessThan(try XCTUnwrap(entries.first), try XCTUnwrap(exits.first), "\(spec.externalId) was exited before it was entered. \(seen)")
        }
        assertTracksSucceeded(snapshot)
        assertServerUser(try XCTUnwrap(host.launchEnvironment[RadarE2EEnvironment.userID]), near: end, stoppedAsOfMs: nil, geofences: [], on: server)
    }

    // @TestmoId:2047
    func testForegroundStopInsideDwellStopGeofenceStopsAndDwellsOnce() throws {
        let form = RadarE2ETrackingForm(preset: .continuous, script: .keepTracking, intervals: Self.intervals)
        let dwellStop = RadarE2EConfiguration.dwellStop
        let server = try Self.stagingServer()
        let (host, first) = try launchJourney(form, fixtures: [dwellStop], on: server)

        // Metres from dwell-stop's centre: landing 150 north, stop A 60 north, stop B 60 south.
        // A to B (120 m) exceeds stopDistance (70) from every fix on the walk to A, so the SDK reports moving at B,
        // and exceeds serverTolerance (100), so a stale server read at A can't pass the final check at B.
        let landing = dwellStop.center.south(by: -150)
        let stopA = dwellStop.center.south(by: -60)
        let stopB = dwellStop.center.south(by: 60)
        let entered = GeofenceEvent(type: Self.entered, externalId: dwellStop.externalId)
        let dwelled = GeofenceEvent(type: Self.dwelled, externalId: dwellStop.externalId)
        let exited = GeofenceEvent(type: Self.exited, externalId: dwellStop.externalId)

        var snapshot = try jumpAndWalk(host, from: first, through: [landing, stopA])
        snapshot = try hold(host, form: form, for: [entered], inside: [dwellStop.externalId])
        snapshot = try hold(host, form: form, for: [dwelled], inside: [dwellStop.externalId])
        snapshot = try waitForTrack(host, after: 0, near: stopA, stopped: true, within: form.stopTimeout).snapshot

        // One jump, so no fix lands partway and restarts the SDK's stop clock short of B.
        Self.setDeviceLocation(stopB)
        let moving = try waitForTrack(host, after: snapshot.respondedTracks.count, near: stopB, stopped: false, within: form.trackAfterMoveTimeout)
        let stoppedAtB = try waitForTrack(host, after: moving.index + 1, near: stopB, stopped: true, within: form.stopTimeout)
        // One more track after the stop, so a duplicate event on the next response shows before the counts.
        snapshot = try waitForTrack(host, after: stoppedAtB.index + 1, near: stopB, stopped: true, within: form.trackAfterMoveTimeout).snapshot

        let seen = "Geofence events: \(snapshot.geofenceEvents)."
        let entries = snapshot.trackIndexes(of: entered)
        let dwells = snapshot.trackIndexes(of: dwelled)
        XCTAssertEqual(entries.count, 1, "\(dwellStop.externalId) was entered \(entries.count) times. \(seen)")
        XCTAssertEqual(dwells.count, 1, "\(dwellStop.externalId) was dwelled in \(dwells.count) times. \(seen)")
        XCTAssertEqual(snapshot.trackIndexes(of: exited), [], "\(dwellStop.externalId) was exited. \(seen)")
        let entryIndex = try XCTUnwrap(entries.first)
        let dwellIndex = try XCTUnwrap(dwells.first)
        XCTAssertLessThan(entryIndex, dwellIndex, "\(dwellStop.externalId) was dwelled in before it was entered. \(seen)")
        try assertDwellLandsOnFirstTrackAfterThreshold(of: dwellStop, in: snapshot.respondedTracks, entryIndex: entryIndex, dwellIndex: dwellIndex)

        assertTracksSucceeded(snapshot)
        let stoppedAtMs = try XCTUnwrap(stoppedAtB.snapshot.respondedTracks[stoppedAtB.index].userUpdatedAtMs, "The first stopped track at B had no user.updatedAt.")
        assertServerUser(
            try XCTUnwrap(host.launchEnvironment[RadarE2EEnvironment.userID]), near: stopB, stoppedAsOfMs: stoppedAtMs, geofences: [dwellStop.externalId], on: server)
    }
}
