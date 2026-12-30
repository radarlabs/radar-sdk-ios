import CoreLocation

@testable import RadarSDK

struct RadarE2EFailure: LocalizedError {
    let message: String
    /// The SDK state a `trackOnce` run that never called back ended with. Nil for any other failure.
    var useSwiftLocationManager: Bool?
    var locationEvents: [String]?

    init(_ message: String) {
        self.message = message
    }

    var errorDescription: String? { message }
}

/// Drives the Radar SDK against the live API. Create one per test, and call `reset()` when the test ends.
///
/// Failure messages never include log lines, headers or the publishable key. They name the field that mismatched and its value.
@MainActor
final class RadarE2ESDK: NSObject, RadarDelegate {
    /// What `trackOnce` reported, plus the track requests and responses the SDK logged while it ran.
    struct TrackOnceOutcome: @unchecked Sendable {  // RadarUser and RadarEvent are not Sendable; the outcome stays on the main actor.
        let status: RadarStatus
        let location: CLLocation?
        let events: [RadarEvent]?
        let user: RadarUser?
        var trackExchanges: [RadarE2ETrackLog.Exchange] = []
        /// The SDK config's `useSwiftLocationManagerV2` when the callback arrived.
        var useSwiftLocationManager: Bool?
        /// The location outcomes the SDK logged while `trackOnce` ran.
        var locationEvents: [String] = []

        var trackRequestCount: Int { trackExchanges.count }
    }

    let userID: String

    private static let trackOnceTimeoutSeconds = 25
    private static let fixtureToleranceMeters: CLLocationDistance = 100
    private static let trackingLocationEventCount = 10
    private var trackLog: RadarE2ETrackLog
    private let regionMonitor = CLLocationManager()
    private var failureStatuses: [RadarStatus] = []
    private var regionsAtStop: [RadarE2EResult.Region]?
    /// The form a tracking run launched with, and the options tracking runs with or, with `waitForTrip`, will start with. Nil until the run takes commands.
    private var launchForm: RadarE2ETrackingForm?
    private var requestedOptions: RadarTrackingOptions?
    private var commands: [RadarE2EResult.CommandAck] = []
    private var commandFailure: String?
    private var startedAt = ProcessInfo.processInfo.systemUptime
    /// Seconds since `startTracking` was called, since the config arrived with `waitForTrip`, or since the scenario started on `resumeTracking`, on a monotonic clock.
    private var elapsed: TimeInterval { ProcessInfo.processInfo.systemUptime - startedAt }

    /// With `resume`, keeps the settings and regions an earlier run left, so the SDK starts tracking again by itself. Throws unless the persisted user ID is the configured one.
    /// Without it, throws when regions from an earlier run are still monitored after `RadarE2ETrackingForm.regionsClearedWait`.
    init(configuration: RadarE2EConfiguration, resume: Bool) async throws {
        let persistedUserID = Radar.getUserId()
        if resume, persistedUserID != configuration.userID {
            throw RadarE2EFailure("The persisted userId was \(persistedUserID ?? "missing"), not \(configuration.userID).")
        }
        userID = configuration.userID
        let absoluteString = configuration.baseURL.absoluteString
        let host = absoluteString.hasSuffix("/") ? String(absoluteString.dropLast()) : absoluteString
        trackLog = RadarE2ETrackLog(host: host)
        super.init()
        // The SDK persists its cached location permission, log level and config across launches. Start each run clean.
        if !resume, let domain = Bundle.main.bundleIdentifier {
            UserDefaults.standard.removePersistentDomain(forName: domain)
        }
        UserDefaults.standard.set(host, forKey: "radar-host")
        // Monitored regions outlive the process and the wipe above, so clear the ones an earlier tracking run left behind.
        // Core Location lists them until the removal lands, so wait until none is listed.
        if !resume {
            for region in regionMonitor.monitoredRegions {
                regionMonitor.stopMonitoring(for: region)
            }
            let cleared = await Self.wait(seconds: RadarE2ETrackingForm.regionsClearedWait) { regionMonitor.monitoredRegions.isEmpty }
            guard cleared else { throw RadarE2EFailure("Regions from an earlier run were still monitored.") }
        }
        // The override forces debug logs regardless of the server's config and keeps the SDK from printing them, headers and key included, to the console.
        RadarLogger.shared.logLevelOverride = .debug
        Radar.setDelegate(self)
        Radar.initialize(publishableKey: configuration.publishableKey)
        if !resume {
            Radar.setUserId(userID)
        }
    }

    /// Initializes the SDK with the key and host the last scenario run stored, as an app does when iOS relaunches it, so the SDK resumes tracking by itself.
    /// Does nothing when no run stored a key.
    static func initializeFromLastRun() {
        guard let publishableKey = RadarSettings.publishableKey else { return }
        // With no override the SDK prints its log, request headers and key included, to the console.
        RadarLogger.shared.logLevelOverride = RadarLogLevel.none
        Radar.initialize(publishableKey: publishableKey)
    }

    nonisolated func didLog(message: String) {
        MainActor.assumeIsolated {
            trackLog.record(message)
        }
    }

    nonisolated func didFail(status: RadarStatus) {
        // The SDK may call from any thread.
        Task { @MainActor in
            failureStatuses.append(status)
        }
    }

    /// Calls the `Radar.trackOnce` form, waits for its callback, then for the SDK's pending log lines to reach the delegate.
    /// Throws if the callback never arrives. A request or response the SDK did not log shows up in `trackExchanges`, not as a throw.
    func trackOnce(form: RadarE2ETrackOnceForm) async throws -> TrackOnceOutcome {
        let exchangesBefore = trackLog.exchanges.count
        let locationEventsBefore = trackLog.locationEvents.count
        let (callbacks, callback) = AsyncStream<TrackOnceOutcome>.makeStream(bufferingPolicy: .bufferingNewest(1))
        // Not a sleeping Task: a cancelled `Task.sleep` throws CancellationError, and XCTest then reports that in place of the test's own failure.
        let timeout = DispatchWorkItem { callback.finish() }
        DispatchQueue.main.asyncAfter(deadline: .now() + .seconds(Self.trackOnceTimeoutSeconds), execute: timeout)
        defer { timeout.cancel() }

        let completionHandler: RadarTrackCompletionHandler = { status, location, events, user in
            callback.yield(TrackOnceOutcome(status: status, location: location, events: events, user: user))
            callback.finish()
        }
        switch form {
        case .plain:
            Radar.trackOnce(completionHandler: completionHandler)
        case .desiredAccuracy(let accuracy, let beacons):
            Radar.trackOnce(desiredAccuracy: Self.radarAccuracy(accuracy), beacons: beacons, completionHandler: completionHandler)
        case .location:
            Radar.trackOnce(location: RadarE2EConfiguration.location, completionHandler: completionHandler)
        }
        var iterator = callbacks.makeAsyncIterator()
        guard var outcome = await iterator.next() else {
            await RadarLogger.shared.awaitPendingLogs()
            var failure = RadarE2EFailure("trackOnce did not call back within \(Self.trackOnceTimeoutSeconds) seconds.")
            failure.useSwiftLocationManager = RadarSettings.sdkConfiguration?.useSwiftLocationManagerV2
            failure.locationEvents = Array(trackLog.locationEvents.dropFirst(locationEventsBefore))
            throw failure
        }
        outcome.useSwiftLocationManager = RadarSettings.sdkConfiguration?.useSwiftLocationManagerV2
        await RadarLogger.shared.awaitPendingLogs()
        outcome.trackExchanges = trackLog.exchanges(since: exchangesBefore)
        outcome.locationEvents = Array(trackLog.locationEvents.dropFirst(locationEventsBefore))
        return outcome
    }

    /// Throws unless the SDK callback, the logged track request and the logged server response all agree on a foreground update for this user at the fixture, with the source `form` reports.
    func assertForegroundSuccess(_ outcome: TrackOnceOutcome, form: RadarE2ETrackOnceForm) throws {
        let source = Self.expectedSource(for: form)
        try assertCallback(outcome, source: source)
        guard outcome.trackExchanges.count == 1, let exchange = outcome.trackExchanges.first else {
            throw RadarE2EFailure("Expected one track request, observed \(outcome.trackRequestCount).")
        }
        try assertRequest(exchange, source: source)
        try assertResponse(exchange, source: source)
    }

    /// Runs a named scenario and summarizes it for a UI test. When `trackOnce` succeeds, a failed `assertForegroundSuccess` is reported in `failure`.
    /// A tracking scenario returns only when its task is cancelled. It passes `progress` a snapshot about every second.
    func run(
        _ scenario: RadarE2EScenario, form: RadarE2ETrackOnceForm, trackingForm: RadarE2ETrackingForm, progress: (RadarE2EResult) -> Void
    ) async -> RadarE2EResult {
        switch scenario {
        case .trackOnce:
            do {
                let outcome = try await trackOnce(form: form)
                var failure: String?
                if outcome.status == .success {
                    do {
                        try assertForegroundSuccess(outcome, form: form)
                    } catch {
                        failure = error.localizedDescription
                    }
                }
                return result(for: outcome, failure: failure)
            } catch {
                let failure = error as? RadarE2EFailure
                return .failed(error.localizedDescription, useSwiftLocationManager: failure?.useSwiftLocationManager, locationEvents: failure?.locationEvents)
            }
        case .startTracking:
            return await track(trackingForm, resume: false, progress: progress)
        case .resumeTracking:
            return await track(trackingForm, resume: true, progress: progress)
        }
    }

    func reset() {
        Radar.stopTracking()
        Radar.setDelegate(nil)
        // Keep an override set: with none, the SDK prints late log lines, including request headers, to the console.
        RadarLogger.shared.logLevelOverride = RadarLogLevel.none
    }

    private static func radarAccuracy(_ accuracy: RadarE2EDesiredAccuracy) -> RadarTrackingOptionsDesiredAccuracy {
        switch accuracy {
        case .high: .high
        case .medium: .medium
        case .low: .low
        }
    }

    /// The location source the server and SDK report for the form: a fix from the device, or the location the caller passed in.
    private static func expectedSource(for form: RadarE2ETrackOnceForm) -> String {
        switch form {
        case .plain, .desiredAccuracy: "FOREGROUND_LOCATION"
        case .location: "MANUAL_LOCATION"
        }
    }

    private func assertCallback(_ outcome: TrackOnceOutcome, source: String) throws {
        guard let user = outcome.user else { throw RadarE2EFailure("trackOnce returned no user.") }
        try check(user.userId == userID, "The SDK user's userId was \(user.userId ?? "missing"), not \(userID).")
        try check(isNearFixture(user.location), "The SDK user's location was more than 100 m from the fixture.")
        try check(user.foreground, "The SDK user was not marked foreground.")
        let callbackSource = Radar.stringForLocationSource(user.source)
        try check(callbackSource == source, "The SDK user's source was \(callbackSource), not \(source).")
        try check(!Radar.isTracking(), "Background tracking was on after trackOnce.")
    }

    private func assertRequest(_ exchange: RadarE2ETrackLog.Exchange, source: String) throws {
        guard let request = exchange.request else { throw RadarE2EFailure("The SDK did not log the track request params.") }
        try check(request.foreground == true, "The track request foreground was \(describe(request.foreground)), not true.")
        try check(request.source == source, "The track request source was \(describe(request.source)), not \(source).")
        try check(request.userId == userID, "The track request userId was \(describe(request.userId)), not \(userID).")
        try check(
            isNearFixture(latitude: request.latitude, longitude: request.longitude),
            "The track request location was \(describe(request.latitude)), \(describe(request.longitude)), more than 100 m from the fixture.")
    }

    private func assertResponse(_ exchange: RadarE2ETrackLog.Exchange, source: String) throws {
        guard let statusCode = exchange.statusCode else { throw RadarE2EFailure("The SDK logged the track request but no track response.") }
        try check(statusCode == 200, "The track response statusCode was \(statusCode), not 200.")
        guard let user = exchange.response?.user else { throw RadarE2EFailure("The SDK did not log a track response with a user.") }
        if let code = exchange.response?.meta?.code {
            try check(code == 200, "The track response meta.code was \(code), not 200.")
        }
        try check(user.userId == userID, "The track response user.userId was \(describe(user.userId)), not \(userID).")
        try check(user.foreground == true, "The track response user.foreground was \(describe(user.foreground)), not true.")
        try check(user.source == source, "The track response user.source was \(describe(user.source)), not \(source).")
        let coordinates = user.location?.coordinates ?? []
        try check(
            coordinates.count == 2 && isNearFixture(latitude: coordinates[1], longitude: coordinates[0]),
            "The track response user.location.coordinates were \(coordinates), more than 100 m from the fixture.")
    }

    private func result(for outcome: TrackOnceOutcome, failure: String?) -> RadarE2EResult {
        RadarE2EResult(
            status: Radar.stringForStatus(outcome.status),
            userIdMatches: outcome.user?.userId == userID,
            foreground: outcome.user?.foreground,
            source: outcome.user.map { Radar.stringForLocationSource($0.source) },
            trackRequestCount: outcome.trackRequestCount,
            failure: failure, useSwiftLocationManager: outcome.useSwiftLocationManager, locationEvents: outcome.locationEvents)
    }

    private func isNearFixture(_ location: CLLocation) -> Bool {
        location.distance(from: RadarE2EConfiguration.location) < Self.fixtureToleranceMeters
    }

    private func isNearFixture(latitude: Double?, longitude: Double?) -> Bool {
        guard let latitude, let longitude else { return false }
        return isNearFixture(CLLocation(latitude: latitude, longitude: longitude))
    }

    private func describe<T>(_ value: T?) -> String {
        value.map { "\($0)" } ?? "missing"
    }

    private func check(_ condition: Bool, _ message: @autoclosure () -> String) throws {
        guard condition else { throw RadarE2EFailure(message()) }
    }
}

extension RadarE2ESDK {
    /// Starts tracking with the form's preset unless `resume` or the script is `waitForTrip`, then calls `progress` with a snapshot about every second until the task is cancelled.
    private func track(_ form: RadarE2ETrackingForm, resume: Bool, progress: (RadarE2EResult) -> Void) async -> RadarE2EResult {
        startedAt = ProcessInfo.processInfo.systemUptime
        let options = Self.trackingOptions(for: form)
        if !resume {
            // The config arrives after initialize and picks the location manager that startTracking uses, so start only once it is stored.
            // RadarSettings.sdkConfiguration is never nil: it falls back to defaults.
            let configArrived = await Self.wait(seconds: RadarE2ETrackingForm.configWait) { RadarUserDefaults.dictionary(forKey: .sdkConfiguration) != nil }
            guard configArrived else { return .failed("The SDK config never arrived.") }
            // Counted from here, not from the config wait, so a track sooner than one interval means startTracking sent one at once.
            startedAt = ProcessInfo.processInfo.systemUptime
        }
        // Commands run from here, so none reaches `startTracking` before the config. Nothing awaits between this and `startTracking`.
        launchForm = form
        requestedOptions = options
        if !resume, form.script != .waitForTrip {
            Radar.startTracking(trackingOptions: options)
        }
        while !Task.isCancelled {
            if regionsAtStop == nil, shouldStop(for: form.script) {
                regionsAtStop = monitoredRegions()
                Radar.stopTracking()
            }
            progress(trackingResult())
            try? await Task.sleep(nanoseconds: NSEC_PER_SEC)
        }
        return trackingResult()
    }

    /// Runs the command a UI test opened the host with, and records its ack once it finishes, with a failure when the SDK called back with an error. A URL the host can't run, or a command before tracking has started, sets a failure and records none. The failure text never echoes the URL.
    func perform(commandURL url: URL) {
        guard let command = RadarE2ECommand(url: url) else {
            commandFailure = "The host got a command it can't run."
            return
        }
        guard let launchForm else {
            commandFailure = "A command arrived before tracking started."
            return
        }
        let ack = RadarE2EResult.CommandAck(command: command, trackRequestCount: trackLog.exchanges.count, elapsed: elapsed)
        let finish: @MainActor (RadarStatus) -> Void = { [self] status in
            if status != .success { commandFailure = "A command ended with \(Radar.stringForStatus(status))." }
            commands.append(ack)
        }
        switch command {
        case .setPreset(let preset):
            let options = Self.trackingOptions(for: RadarE2ETrackingForm(preset: preset, script: launchForm.script, intervals: launchForm.intervals))
            Radar.startTracking(trackingOptions: options)
            requestedOptions = options
            finish(.success)
        case .startTrip(let destinations): startTrip(to: destinations, trackingOptions: Radar.isTracking() ? nil : requestedOptions, completion: finish)
        case .completeTripLeg: Radar.updateCurrentTripLeg(status: .completed) { status, _, _, _ in MainActor.assumeIsolated { finish(status) } }
        case .completeTrip: Radar.completeTrip { status, _, _ in MainActor.assumeIsolated { finish(status) } }
        case .cancelTrip: Radar.cancelTrip { status, _, _ in MainActor.assumeIsolated { finish(status) } }
        }
    }

    /// Polls `condition` on the main actor every 100 ms. Returns false when `seconds` pass first.
    private static func wait(seconds: TimeInterval, until condition: () -> Bool) async -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + seconds
        while !condition() {
            guard ProcessInfo.processInfo.systemUptime < deadline else { return false }
            try? await Task.sleep(nanoseconds: 100 * NSEC_PER_MSEC)
        }
        return true
    }

    private func shouldStop(for script: RadarE2ETrackingScript) -> Bool {
        switch script {
        case .keepTracking, .waitForTrip: false
        case .stopAfterFirstTrack: trackLog.exchanges.contains { $0.statusCode != nil } && regionMonitor.monitoredRegions.contains { $0.identifier.hasPrefix("radar_") }
        }
    }

    /// What the SDK has sent and monitors so far. `status` is the first failure the delegate got. `failure` names a harness precondition that broke: a command it couldn't run or that ended in an error, or remote tracking options.
    private func trackingResult() -> RadarE2EResult {
        let tracks = trackLog.exchanges.map { exchange in
            RadarE2EResult.Track(
                userIdMatches: exchange.request?.userId == userID, foreground: exchange.request?.foreground, source: exchange.request?.source,
                latitude: exchange.request?.latitude, longitude: exchange.request?.longitude, accuracy: exchange.request?.accuracy,
                updatedAtMsDiff: exchange.request?.updatedAtMsDiff, requestStopped: exchange.request?.stopped, statusCode: exchange.statusCode,
                events: exchange.response?.events?.map { .init(type: $0.type, geofenceExternalId: $0.geofence?.externalId, tripExternalId: $0.trip?.externalId) },
                stopped: exchange.response?.user?.stopped, userUpdatedAtMs: exchange.response?.user?.updatedAtMs,
                geofences: exchange.response?.user?.geofences?.compactMap(\.externalId), tripExternalId: exchange.response?.user?.trip?.externalId)
        }
        let isTracking = Radar.isTracking()
        let ranWithOtherOptions = isTracking && requestedOptions.map { !Radar.getTrackingOptions().isEqual($0) } == true
        return RadarE2EResult(
            status: failureStatuses.first.map(Radar.stringForStatus) ?? "SUCCESS", userIdMatches: tracks.allSatisfy(\.userIdMatches), foreground: nil, source: nil, trackRequestCount: tracks.count,
            failure: commandFailure ?? (ranWithOtherOptions ? "Tracking used options other than the requested preset: the project returned remote tracking options." : nil),
            isTracking: isTracking, tracks: tracks, timerStartCount: trackLog.timerStartCount, regions: monitoredRegions(),
            elapsed: elapsed, useSwiftLocationManager: RadarSettings.sdkConfiguration?.useSwiftLocationManagerV2,
            regionsAtStop: regionsAtStop, failures: failureStatuses.map(Radar.stringForStatus), locationEvents: Array(trackLog.locationEvents.suffix(Self.trackingLocationEventCount)),
            commands: commands)
    }

    private static func trackingOptions(for form: RadarE2ETrackingForm) -> RadarTrackingOptions {
        let options: RadarTrackingOptions
        switch form.preset {
        case .continuous: options = .presetContinuous
        case .responsive: options = .presetResponsive
        }
        if form.intervals == .custom {
            // 0 means no timed updates while stopped (`presetResponsive`); custom only speeds a preset up, so it stays 0.
            if options.desiredStoppedUpdateInterval != 0 {
                options.desiredStoppedUpdateInterval = RadarE2ETrackingForm.customInterval
            }
            options.desiredMovingUpdateInterval = RadarE2ETrackingForm.customInterval
            options.desiredSyncInterval = RadarE2ETrackingForm.customSyncInterval
            options.stopDuration = RadarE2ETrackingForm.customStopDuration
        }
        return options
    }

    private func monitoredRegions() -> [RadarE2EResult.Region] {
        regionMonitor.monitoredRegions.map { region in
            let circle = region as? CLCircularRegion
            return RadarE2EResult.Region(
                identifier: region.identifier, latitude: circle?.center.latitude, longitude: circle?.center.longitude, radius: circle?.radius)
        }
    }
}
