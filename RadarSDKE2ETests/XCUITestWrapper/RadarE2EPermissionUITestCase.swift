import CoreLocation
import XCTest

extension RadarE2EResult.Track {
    func distance(from location: CLLocation) -> CLLocationDistance {
        guard let latitude, let longitude else { return .infinity }
        return CLLocation(latitude: latitude, longitude: longitude).distance(from: location)
    }
}

extension RadarE2EResult {
    /// The tracks whose server response the host has logged.
    var respondedTracks: [Track] { (tracks ?? []).filter { $0.statusCode != nil } }

    /// The regions the SDK's bubble geofence made.
    var bubbleRegions: [Region] { (regions ?? []).bubbles }
}

extension [RadarE2EResult.Region] {
    var bubbles: [Element] { filter { $0.identifier.hasPrefix("radar_bubble_") } }
}

extension RadarE2ETrackingForm {
    /// Slack for the launch, the fix and the round trip.
    static let margin: TimeInterval = 15

    /// Counted from launch: the host clears old regions, then waits for the SDK config, and a failed fix (`ERROR_LOCATION` is allowed) costs a whole tick, so the first track can take two.
    var firstTrackTimeout: TimeInterval { Self.regionsClearedWait + Self.configWait + 2 * updateInterval + Self.margin }
    /// A fix taken before the move costs a tick and a failed fix another, so the track at the moved location can take three.
    var trackAfterMoveTimeout: TimeInterval { 3 * updateInterval + Self.margin }
    /// More than three ticks: a timer that ran would still send two tracks after one failed fix, and one track is allowed from the SDK's location monitoring.
    var timerQuietWindow: TimeInterval { 3 * updateInterval + Self.margin }
    /// The stop comes `stopDuration` after the last move, on the next tick; a failed fix costs another.
    var stopTimeout: TimeInterval { stopDuration + 2 * updateInterval + Self.margin }
}

/// Base class for UI tests that run a `RadarE2ETestHost` scenario behind the system location prompts.
@MainActor
class RadarE2EPermissionUITestCase: XCTestCase {
    /// A button on the system location prompt. Each raw value is its label on the iOS 26.2 simulator.
    enum PromptAnswer: String {
        case allowOnce = "Allow Once"
        case allowWhileUsing = "Allow While Using App"
        case dontAllow = "Don\u{2019}t Allow"
        case changeToAlwaysAllow = "Change to Always Allow"
        case keepOnlyWhileUsing = "Keep Only While Using"
    }

    private static let promptTimeout: TimeInterval = 20
    private static let resultTimeout: TimeInterval = 60
    /// How long the host may take to ack a command: the URL's hand-off to the app, a trip command's request, which the SDK gives 10 s, and about a second to publish.
    static let commandAckTimeout: TimeInterval = 20
    /// The host publishes about once a second.
    static let snapshotTimeout: TimeInterval = 5
    /// `RADAR_E2E_TRACKING_OPTIONS=preset` runs the SDK presets unchanged. Unset, empty or anything else runs the custom intervals.
    static let intervals: RadarE2ETrackingIntervals = ProcessInfo.processInfo.environment["RADAR_E2E_TRACKING_OPTIONS"] == "preset" ? .preset : .custom

    override func setUpWithError() throws {
        continueAfterFailure = false
    }

    /// Resets the host's location permission, launches it, answers each prompt in order, and returns the scenario result.
    /// The host makes the `trackOnce` call that `form` names.
    func run(
        _ scenario: RadarE2EScenario, request: RadarE2EPermissionRequest, answers: [PromptAnswer], form: RadarE2ETrackOnceForm = .plain
    ) throws -> RadarE2EResult {
        let environment = try form == .plain ? [:] : [RadarE2EEnvironment.trackOnceForm: XCTUnwrap(String(data: JSONEncoder().encode(form), encoding: .utf8))]
        let host = try launch(scenario, request: request, answers: answers, environment: environment)
        return try trackOnceResult(of: host)
    }

    /// Resets the host's location permission, launches it with `environment` added to the variables it reads, and answers each prompt in order.
    /// A key in `environment` never replaces the scenario, permission request, base URL or key.
    /// When the test ends, the host loses its location permission and is terminated.
    func launch(
        _ scenario: RadarE2EScenario, request: RadarE2EPermissionRequest, answers: [PromptAnswer], environment: [String: String] = [:]
    ) throws -> XCUIApplication {
        let processEnvironment = ProcessInfo.processInfo.environment
        let host = XCUIApplication(bundleIdentifier: "io.radar.RadarE2ETestHost")
        host.resetAuthorizationStatus(for: .location)
        // On BrowserStack a low-accuracy trackOnce got a real fix with about 5 km accuracy, or none, so set the fixture as the device location.
        if #available(iOS 16.4, *) {
            XCUIDevice.shared.location = XCUILocation(location: RadarE2EConfiguration.location)
        }
        host.launchEnvironment = [
            RadarE2EEnvironment.scenario: scenario.rawValue,
            RadarE2EEnvironment.permissionRequest: request.rawValue,
            RadarE2EEnvironment.userID: "ios-e2e-" + UUID().uuidString,
            "RADAR_E2E_BASE_URL": try XCTUnwrap(processEnvironment["RADAR_E2E_BASE_URL"], "Set RADAR_E2E_BASE_URL."),
            "RADAR_E2E_PUBLISHABLE_KEY": try XCTUnwrap(processEnvironment["RADAR_E2E_PUBLISHABLE_KEY"], "Set RADAR_E2E_PUBLISHABLE_KEY."),
        ].merging(environment) { current, _ in current }
        host.launch()
        // Revoke location first: a region event after the test, such as a later teardown moving the device, would relaunch the host in the background, and the next test's launch would attach to that process.
        addTeardownBlock { @MainActor in
            host.resetAuthorizationStatus(for: .location)
            host.terminate()
        }

        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        for answer in answers {
            let button = springboard.alerts.buttons[answer.rawValue]
            XCTAssertTrue(
                button.waitForExistence(timeout: Self.promptTimeout),
                "The location prompt never offered \(answer). \(describeScreen(of: host))")
            button.tap()
        }
        return host
    }

    /// The alerts springboard shows and the host's last result, for a failure message.
    func describeScreen(of host: XCUIApplication) -> String {
        "Alerts on screen: \(describeAlerts(on: XCUIApplication(bundleIdentifier: "com.apple.springboard"))). \(describeLatestResult(of: host))"
    }

    private func describeAlerts(on springboard: XCUIApplication) -> String {
        let alerts = springboard.alerts.allElementsBoundByIndex.map { alert in
            "\"\(alert.label)\" with buttons \(alert.buttons.allElementsBoundByIndex.map(\.label))"
        }
        return alerts.isEmpty ? "none" : alerts.joined(separator: "; ")
    }

    /// Describes what the host's result label shows now, for a failure message. It reads the label once, so call it only after a wait has failed.
    /// It names no user ID, key or API URL: only the label text, the result's state, the host's permission steps, the commands it ran, each track's source, status, distance from the fixture and whether its response had the trip, and the SDK's location outcomes.
    func describeLatestResult(of host: XCUIApplication) -> String {
        let label = host.staticTexts["radar-e2e-result"]
        guard label.exists else { return "The host showed no result label." }
        guard let result = Self.decodedResult(of: label) else { return "The host's label read \"\(label.label)\" and had published no result." }
        func text<T>(_ value: T?) -> String { value.map { "\($0)" } ?? "missing" }
        let tracks = (result.tracks ?? []).map { track in
            let metres = track.distance(from: RadarE2EConfiguration.location)
            let distance = metres.isFinite ? "\(Int(metres.rounded())) m" : "no location"
            return "\(track.source ?? "no source") \(track.statusCode.map(String.init) ?? "no response") \(distance)\(track.tripExternalId == nil ? "" : " on trip")"
        }
        let commands = (result.commands ?? []).map { "\($0.command) after \($0.trackRequestCount) track requests" }
        return """
            The host's label read "\(label.label)": status \(result.status); failures \(text(result.failures)); locationAuthorization \(text(result.locationAuthorization)); \
            isTracking \(text(result.isTracking)); elapsed \(text(result.elapsed)) s; useSwiftLocationManager \(text(result.useSwiftLocationManager)); \
            commands \(commands); tracks \(tracks); locationEvents \(text(result.locationEvents)); permissionSteps \(text(result.permissionSteps)).
            """
    }

    /// Terminates the host and launches it again with `resumeTracking`. It neither resets the permission nor sets the device location.
    func relaunch(_ host: XCUIApplication) {
        host.terminate()
        host.launchEnvironment[RadarE2EEnvironment.scenario] = RadarE2EScenario.resumeTracking.rawValue
        host.launchEnvironment[RadarE2EEnvironment.permissionRequest] = RadarE2EPermissionRequest.noRequest.rawValue
        host.launch()
    }

    /// Terminates the host and launches it again to make the `trackOnce` call that `form` names, without a permission request. It neither resets the permission nor sets the device location.
    /// Keeps the scenario, user ID, base URL and key from `launch`.
    func relaunch(_ host: XCUIApplication, form: RadarE2ETrackOnceForm) throws {
        let formJSON = try XCTUnwrap(String(data: JSONEncoder().encode(form), encoding: .utf8))
        host.terminate()
        host.launchEnvironment[RadarE2EEnvironment.trackOnceForm] = formJSON
        host.launchEnvironment[RadarE2EEnvironment.permissionRequest] = RadarE2EPermissionRequest.noRequest.rawValue
        host.launch()
    }

    /// Waits for the result of the host's `trackOnce` run. Call it after `launch` or `relaunch` returns, so it can't read an earlier run's result.
    func trackOnceResult(of host: XCUIApplication) throws -> RadarE2EResult {
        let reported = try result(of: host, within: Self.resultTimeout) { _ in true }
        return try XCTUnwrap(reported, "The host did not report a result. \(describeScreen(of: host))")
    }

    /// Polls the host's result until `condition` holds, and returns the snapshot that first met it. Returns nil when `timeout` passes first.
    /// It skips the waiting result the host publishes before its run starts. A scenario that finishes publishes one result after that, so the first one decoded is the final one. A tracking scenario publishes about once a second.
    /// Throws when the host publishes a failure before the condition holds, because it can then never hold.
    /// Wait for something that happens, never for something that doesn't: a host that stopped publishing would pass that wait.
    func result(
        of host: XCUIApplication, within timeout: TimeInterval, where condition: @escaping @Sendable (RadarE2EResult) -> Bool
    ) throws -> RadarE2EResult? {
        let label = host.staticTexts["radar-e2e-result"]
        // Reading the label again after the wait could return a later snapshot that no longer meets `condition`.
        let matched = FirstMatch()
        let matches = XCTNSPredicateExpectation(
            predicate: NSPredicate { element, _ in
                guard let result = Self.decodedResult(of: element), !result.isWaiting, condition(result) || result.failure != nil else { return false }
                matched.keep(result)
                return true
            }, object: label)
        switch XCTWaiter.wait(for: [matches], timeout: timeout) {
        case .completed: break
        case .timedOut: return nil
        case let outcome: throw WaitError(errorDescription: "The wait for the host's result ended early: \(outcome).")
        }
        let first = try XCTUnwrap(matched.value, "The host reported no result value.")
        if let failure = first.failure, !condition(first) {
            throw WaitError(errorDescription: "The host reported a failure: \(failure)")
        }
        return first
    }

    private struct WaitError: LocalizedError {
        let errorDescription: String?
    }

    /// The first result the wait's predicate matched. XCTest evaluates the predicate off the main actor, so a lock guards it.
    private final class FirstMatch: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: RadarE2EResult?

        var value: RadarE2EResult? {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }

        func keep(_ result: RadarE2EResult) {
            lock.lock()
            defer { lock.unlock() }
            if stored == nil { stored = result }
        }
    }

    /// Nonisolated because XCTest evaluates the predicate outside the main actor.
    private nonisolated static func decodedResult(of element: Any?) -> RadarE2EResult? {
        guard let json = (element as? NSObject)?.value(forKey: "value") as? String else { return nil }
        return try? JSONDecoder().decode(RadarE2EResult.self, from: Data(json.utf8))
    }

    /// Fails unless `trackOnce` succeeded and the host's request, response and callback checks all passed. `source` is the location source the form must report.
    func assertForegroundSuccess(_ result: RadarE2EResult, source: String = "FOREGROUND_LOCATION") {
        XCTAssertEqual(result.status, "SUCCESS", "\(result)")
        XCTAssertNil(result.failure)
        XCTAssertTrue(result.userIdMatches)
        XCTAssertEqual(result.foreground, true)
        XCTAssertEqual(result.source, source)
        XCTAssertEqual(result.trackRequestCount, 1)
    }

    func launchTracking(
        _ form: RadarE2ETrackingForm, request: RadarE2EPermissionRequest, answers: [PromptAnswer]
    ) throws -> XCUIApplication {
        let formJSON = try XCTUnwrap(String(data: JSONEncoder().encode(form), encoding: .utf8))
        return try launch(.startTracking, request: request, answers: answers, environment: [RadarE2EEnvironment.trackingForm: formJSON])
    }

    /// Waits for a result the host published `seconds` after `result`, by the host's own clock. A host that stopped publishing fails this wait.
    func laterResult(of host: XCUIApplication, after earlier: RadarE2EResult, seconds: TimeInterval) throws -> RadarE2EResult {
        try laterResult(of: host, afterElapsed: XCTUnwrap(earlier.elapsed, "The host published no elapsed time."), seconds: seconds)
    }

    /// Waits for a result the host published `seconds` after its `elapsed` read `start`, such as a command ack's. A host that stopped publishing fails this wait.
    func laterResult(of host: XCUIApplication, afterElapsed start: Double, seconds: TimeInterval) throws -> RadarE2EResult {
        let target = start + seconds
        return try XCTUnwrap(
            try result(of: host, within: seconds + Self.snapshotTimeout) { ($0.elapsed ?? 0) >= target },
            "The host published no result \(seconds) s later within \(seconds + Self.snapshotTimeout) s. \(describeLatestResult(of: host))")
    }

    /// Waits until the host has monitored one and the same bubble geofence for `seconds` by its own clock, and returns the snapshot that showed it.
    /// The SDK replaces the bubble on every fix it handles, so each new bubble starts the clock again, and a bubble that lasts `seconds` also means the SDK sent no track in that time.
    func settledBubble(of host: XCUIApplication, form: RadarE2ETrackingForm, for seconds: TimeInterval) throws -> RadarE2EResult {
        // While the device counts as moving, a tick can replace the bubble before `seconds` pass, so allow for the stop.
        let timeout = form.stopTimeout + seconds
        let deadline = Date(timeIntervalSinceNow: timeout)
        var latest = try result(of: host, within: timeout) { $0.bubbleRegions.count == 1 }
        while let start = latest, deadline.timeIntervalSinceNow > 0 {
            let bubble = start.bubbleRegions.map(\.identifier)
            let settledAt = try XCTUnwrap(start.elapsed, "The host published no elapsed time.") + seconds
            latest = try result(of: host, within: seconds + Self.snapshotTimeout) { ($0.elapsed ?? 0) >= settledAt || $0.bubbleRegions.map(\.identifier) != bubble }
            if let latest, bubble.count == 1, latest.bubbleRegions.map(\.identifier) == bubble { return latest }
        }
        throw WaitError(errorDescription: "The host did not monitor the same single bubble geofence for \(seconds) s within \(timeout) s. \(describeLatestResult(of: host))")
    }

    /// Opens `command`'s URL through the system, so the running host gets it, then waits for the host to ack it, and returns the snapshot that first showed the ack and the ack itself.
    /// `XCUIApplication.open` would terminate the host and launch it again with the URL.
    /// `snapshot` is the latest result the test has seen: its acks are the ones before this command. A host that runs no command, or reports a failure with the ack, fails it.
    func send(
        _ command: RadarE2ECommand, to host: XCUIApplication, after snapshot: RadarE2EResult
    ) throws -> (snapshot: RadarE2EResult, ack: RadarE2EResult.CommandAck) {
        let count = snapshot.commands?.count ?? 0
        guard #available(iOS 16.4, *) else { throw XCTSkip("Sending a command needs XCUIDevice.shared.system.open, which needs iOS 16.4.") }
        XCUIDevice.shared.system.open(command.url)
        let acked = try XCTUnwrap(
            try result(of: host, within: Self.commandAckTimeout) { $0.ack(of: command, after: count) != nil },
            "The host did not acknowledge \(command) within \(Self.commandAckTimeout) s. \(describeScreen(of: host))")
        if let failure = acked.failure {
            throw WaitError(errorDescription: "The host acknowledged \(command) but reported a failure: \(failure) \(describeScreen(of: host))")
        }
        return (acked, try XCTUnwrap(acked.ack(of: command, after: count)))
    }

    /// A track the SDK rejected, even after a 200, reaches `didFail`, and remote tracking options set `failure`. Either one means the tracks prove nothing.
    /// `ERROR_LOCATION` is allowed because it sends no track: a real device can fail one location request right after a test moves its spoofed location.
    func assertTrackedCleanly(_ result: RadarE2EResult, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertNotNil(result.failures, "The host reported no failures list.", file: file, line: line)
        XCTAssertEqual((result.failures ?? []).filter { $0 != "ERROR_LOCATION" }, [], "The SDK reported a failure.", file: file, line: line)
        XCTAssertNil(result.failure, file: file, line: line)
    }
}
