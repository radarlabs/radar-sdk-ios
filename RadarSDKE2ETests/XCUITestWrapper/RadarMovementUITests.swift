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

    /// The position of the last of the first tracks to carry each of `events`, or nil while one hasn't come yet.
    func trackIndex(carryingAll events: [GeofenceEvent]) -> Int? {
        let firsts = events.map { trackIndexes(of: $0).first }
        return firsts.contains { $0 == nil } ? nil : firsts.compactMap { $0 }.max()
    }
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
    private nonisolated static let serverLagTimeout: TimeInterval = 10
    private nonisolated static let serverTolerance: CLLocationDistance = 100
    /// How far each side of a geofence's edge a crossing starts and ends.
    private nonisolated static let crossingMargin: CLLocationDistance = 50
    private nonisolated static let entered = "user.entered_geofence"
    private nonisolated static let exited = "user.exited_geofence"
    private nonisolated static let secretKeyPrefix = "prj_test_sk_"

    override func setUpWithError() throws {
        try super.setUpWithError()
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
    private nonisolated static func stagingServer() throws -> RadarE2EServer {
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

    private static func setDeviceLocation(_ location: CLLocation) {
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
    private func jumpAndWalk(_ host: XCUIApplication, from snapshot: RadarE2EResult, through waypoints: [CLLocation]) throws -> RadarE2EResult {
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

    /// Fails with the first `Staging fixtures missing:` message, before the device moves.
    private func checkFixtures(_ specs: [RadarE2EGeofenceSpec], on server: RadarE2EServer) throws {
        for spec in specs {
            if let mismatch = try server.fixtureMismatch(spec, tag: RadarE2EConfiguration.movementTag) {
                XCTFail(mismatch)
                return
            }
        }
    }

    /// Polls the server's user until it is `userId`, near `location`, stopped as `stopped` says (nil skips the check), and in exactly `geofences` of the movement geofences, because the server can lag the tracks it answered.
    private func assertServerUser(_ userId: String, near location: CLLocation, stopped: Bool?, geofences: Set<String>, on server: RadarE2EServer) {
        let seen = LastSeen()
        let matches = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                do {
                    let mismatch = try server.fetchUser(userId).mismatch(
                        userId: userId, near: location, within: Self.serverTolerance, stopped: stopped, geofences: geofences,
                        tag: RadarE2EConfiguration.movementTag)
                    seen.keep(mismatch ?? "no mismatch")
                    return mismatch == nil
                } catch {
                    seen.keep(error.localizedDescription)
                    return false
                }
            }, object: nil)
        if XCTWaiter.wait(for: [matches], timeout: Self.serverLagTimeout) != .completed {
            XCTFail("The server's user did not match within \(Self.serverLagTimeout) s. Last check: \(seen.text)")
        }
    }

    // @TestmoId:2046
    func testForegroundRouteEntersAndExitsEachGeofenceOnce() throws {
        let form = RadarE2ETrackingForm(preset: .continuous, script: .keepTracking, intervals: Self.intervals)
        let geofences = [RadarE2EConfiguration.entryExit, RadarE2EConfiguration.overlapA, RadarE2EConfiguration.overlapB]
        let server = try Self.stagingServer()
        try checkFixtures(geofences, on: server)
        addTeardownBlock { @MainActor in Self.setDeviceLocation(RadarE2EConfiguration.location) }

        let host = try launchTracking(form, request: .whenInUse, answers: [.allowWhileUsing])
        let first = try XCTUnwrap(
            try result(of: host, within: form.firstTrackTimeout) { !$0.respondedTracks.isEmpty },
            "No track got a response within \(form.firstTrackTimeout) s. \(describeLatestResult(of: host))")
        XCTAssertEqual(first.useSwiftLocationManager, true, "The run did not use the Swift location manager.")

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
        assertTrackedCleanly(snapshot)
        for track in snapshot.respondedTracks {
            XCTAssertEqual(track.statusCode, 200)
            XCTAssertTrue(track.userIdMatches)
            if (track.events ?? []).contains(where: { $0.geofenceExternalId != nil }) {
                XCTAssertEqual(track.foreground, true, "A track that carried a geofence event was not sent in the foreground.")
            }
        }
        assertServerUser(try XCTUnwrap(host.launchEnvironment[RadarE2EEnvironment.userID]), near: end, stopped: nil, geofences: [], on: server)
    }
}
