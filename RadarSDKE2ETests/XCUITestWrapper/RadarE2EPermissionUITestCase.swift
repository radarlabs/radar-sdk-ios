import CoreLocation
import XCTest

extension RadarE2EResult.Track {
    func distance(from location: CLLocation) -> CLLocationDistance {
        guard let latitude, let longitude else { return .infinity }
        return CLLocation(latitude: latitude, longitude: longitude).distance(from: location)
    }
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
    /// The host is terminated when the test ends.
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
        addTeardownBlock { @MainActor in host.terminate() }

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
    private func describeScreen(of host: XCUIApplication) -> String {
        "Alerts on screen: \(describeAlerts(on: XCUIApplication(bundleIdentifier: "com.apple.springboard"))). \(describeLatestResult(of: host))"
    }

    private func describeAlerts(on springboard: XCUIApplication) -> String {
        let alerts = springboard.alerts.allElementsBoundByIndex.map { alert in
            "\"\(alert.label)\" with buttons \(alert.buttons.allElementsBoundByIndex.map(\.label))"
        }
        return alerts.isEmpty ? "none" : alerts.joined(separator: "; ")
    }

    /// Describes what the host's result label shows now, for a failure message. It reads the label once, so call it only after a wait has failed.
    /// It names no user ID, key or URL: only the label text, the result's state, the host's permission steps, each track's source, status and distance from the fixture, and the SDK's location outcomes.
    func describeLatestResult(of host: XCUIApplication) -> String {
        let label = host.staticTexts["radar-e2e-result"]
        guard label.exists else { return "The host showed no result label." }
        guard let result = Self.decodedResult(of: label) else { return "The host's label read \"\(label.label)\" and had published no result." }
        func text<T>(_ value: T?) -> String { value.map { "\($0)" } ?? "missing" }
        let tracks = (result.tracks ?? []).map { track in
            let metres = track.distance(from: RadarE2EConfiguration.location)
            return "\(track.source ?? "no source") \(track.statusCode.map(String.init) ?? "no response") \(metres.isFinite ? "\(Int(metres.rounded())) m" : "no location")"
        }
        return """
            The host's label read "\(label.label)": status \(result.status); failures \(text(result.failures)); locationAuthorization \(text(result.locationAuthorization)); \
            isTracking \(text(result.isTracking)); elapsed \(text(result.elapsed)) s; useSwiftLocationManager \(text(result.useSwiftLocationManager)); \
            tracks \(tracks); locationEvents \(text(result.locationEvents)); permissionSteps \(text(result.permissionSteps)).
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
}
