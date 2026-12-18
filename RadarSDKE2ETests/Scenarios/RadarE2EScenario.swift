import Foundation

/// Environment variables a UI test sets to tell the host app what to run.
enum RadarE2EEnvironment {
    static let scenario = "RADAR_E2E_SCENARIO"
    static let permissionRequest = "RADAR_E2E_PERMISSION_REQUEST"
    /// The JSON-encoded `RadarE2ETrackOnceForm`. When absent, the host runs `.plain`.
    static let trackOnceForm = "RADAR_E2E_TRACK_ONCE_FORM"
    /// The JSON-encoded `RadarE2ETrackingForm`. When absent, the host tracks with `presetContinuous` at the `.custom` intervals and `.keepTracking`.
    static let trackingForm = "RADAR_E2E_TRACKING_FORM"
    /// The user ID the UI test generated. The host sets it, or on `resumeTracking` checks the persisted one against it.
    static let userID = "RADAR_E2E_USER_ID"
}

/// A journey the host app can run, named by `RadarE2EEnvironment.scenario`.
enum RadarE2EScenario: String {
    case trackOnce
    /// Calls `startTracking` and keeps reporting what the SDK sent and monitors until the app ends.
    case startTracking
    /// Keeps the settings and monitored regions a `startTracking` run left, never calls `startTracking`, and reports like `startTracking`.
    case resumeTracking
}

/// The public `trackOnce` call the host app makes.
enum RadarE2ETrackOnceForm: Codable, Equatable {
    /// `trackOnce()`
    case plain
    /// `trackOnce(desiredAccuracy:beacons:)`
    case desiredAccuracy(RadarE2EDesiredAccuracy, beacons: Bool)
    /// `trackOnce(location:)` at the fixture location. It needs no location permission.
    case location
}

enum RadarE2EDesiredAccuracy: String, Codable {
    case high, medium, low
}

/// The tracking options and the script the host runs for `.startTracking`.
struct RadarE2ETrackingForm: Codable {
    let preset: RadarE2ETrackingPreset
    let script: RadarE2ETrackingScript
    let intervals: RadarE2ETrackingIntervals

    /// The custom moving interval, and the stopped interval when the preset has one, in seconds. Must stay above 5: at or below it `presetContinuous` switches from its timer to continuous updates.
    static let customInterval: Int32 = 10
    /// The custom sync interval, in seconds. Keep it below `customInterval` to allow for variation in when location fixes arrive.
    static let customSyncInterval: Int32 = 5
    /// The custom stop duration, in seconds. `stopDistance` keeps the preset's 70 m.
    static let customStopDuration: Int32 = 20
    /// How long the host waits for regions from an earlier run to clear before it initializes the SDK, in seconds. The UI tests allow for it.
    static let regionsClearedWait: TimeInterval = 10
    /// How long the host waits for the SDK config before it starts tracking, in seconds. The UI tests allow for it.
    static let configWait: TimeInterval = 15

    /// The moving timer interval tracking runs with: `customInterval`, or the SDK preset's 30 s (`presetContinuous`) or 150 s (`presetResponsive`).
    var updateInterval: TimeInterval {
        switch (intervals, preset) {
        case (.custom, _): TimeInterval(Self.customInterval)
        case (.preset, .continuous): 30
        case (.preset, .responsive): 150
        }
    }

    /// How long the device must stay within `stopDistance` before the SDK reports it stopped: `customStopDuration`, or the SDK presets' 140 s.
    var stopDuration: TimeInterval {
        switch intervals {
        case .custom: TimeInterval(Self.customStopDuration)
        case .preset: 140
        }
    }
}

/// Which intervals a tracking form runs with. `RADAR_E2E_TRACKING_OPTIONS` picks it in the UI test process.
enum RadarE2ETrackingIntervals: String, Codable {
    /// The preset with its moving interval set to `RadarE2ETrackingForm.customInterval` and its sync interval to `customSyncInterval`. A nonzero stopped interval is set to `customInterval` too; a stopped interval of 0 (`presetResponsive`: no updates while stopped) stays 0.
    /// Its stop duration is `customStopDuration`, and its stop distance stays the preset's 70 m.
    case custom
    /// The SDK preset unchanged, including its 140 s stop duration.
    case preset
}

/// The `RadarTrackingOptions` preset passed to `startTracking`.
enum RadarE2ETrackingPreset: String, Codable {
    case continuous
    case responsive
}

/// What the host does once tracking has started.
enum RadarE2ETrackingScript: String, Codable {
    /// Tracks until the app ends.
    case keepTracking
    /// Calls `stopTracking` once, when a track has a response and the app monitors a region of the SDK's, and keeps reporting.
    case stopAfterFirstTrack
}

/// A command a UI test sends the running host through its URL scheme. New commands (FENCE-3297's trip calls) add a case, its URL and its parse.
enum RadarE2ECommand: Codable, Equatable, CustomStringConvertible {
    /// Calls `startTracking` with the preset at the launch form's intervals and script.
    case setPreset(RadarE2ETrackingPreset)

    static let scheme = "radare2e"

    /// `radare2e://setPreset?preset=<RadarE2ETrackingPreset.rawValue>`.
    var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        switch self {
        case .setPreset(let preset):
            components.host = "setPreset"
            components.queryItems = [URLQueryItem(name: "preset", value: preset.rawValue)]
        }
        return components.url!
    }

    var description: String { url.absoluteString }

    /// Nil for any URL that isn't a command the host runs.
    init?(url: URL) {
        guard url.scheme == Self.scheme, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let preset = components.queryItems?.first { $0.name == "preset" }?.value.flatMap(RadarE2ETrackingPreset.init(rawValue:))
        switch (components.host, preset) {
        case ("setPreset", let preset?): self = .setPreset(preset)
        default: return nil
        }
    }
}

/// The location permission the host app requests before it runs a scenario.
enum RadarE2EPermissionRequest: String {
    case noRequest = "none"
    case whenInUse
    case always
}

/// What the host app reports to a UI test, JSON-encoded in the result label's accessibility value.
struct RadarE2EResult: Codable {
    let status: String
    let userIdMatches: Bool
    let foreground: Bool?
    let source: String?
    let trackRequestCount: Int
    let failure: String?
    /// The host's location authorization when the run ended, such as `authorizedWhenInUse`. The host app sets it.
    var locationAuthorization: String?
    /// `Radar.isTracking()`. Set for tracking scenarios.
    var isTracking: Bool?
    /// Every track exchange the SDK logged since the run started. Set for tracking scenarios.
    var tracks: [Track]?
    /// Every region the app monitors. Set for tracking scenarios.
    var regions: [Region]?
    /// Seconds since `startTracking` was called, or since the scenario started on `resumeTracking`, on a monotonic clock. A UI test waits for it to advance, so a host that stopped publishing can't pass a quiet window. Set for tracking scenarios.
    var elapsed: Double?
    /// The SDK config's `useSwiftLocationManagerV2`, which tells which location manager the run exercised. Set for every scenario that ran. `trackOnce` reads it when its callback arrives, or when it gives up waiting for one.
    var useSwiftLocationManager: Bool?
    /// The regions the host monitored when `stopAfterFirstTrack` called `stopTracking`. Nil until then.
    var regionsAtStop: [Region]?
    /// Every `didFail(status:)` the delegate got, in order. `status` is only the first. Set for tracking scenarios.
    var failures: [String]?
    /// The SDK's location outcomes, in order: "handled <SOURCE>", "timeout", or "error <domain> <code>". `trackOnce` reports those since the call began, tracking scenarios the last 10.
    var locationEvents: [String]?
    /// The steps the host took to get its location permission, each with the seconds since launch, such as `0.3 s requested whenInUse`. The host app sets it on every result.
    var permissionSteps: [String]?
    /// Every command the host ran, in order. Set for tracking scenarios.
    var commands: [CommandAck]?

    /// The status of the result the host publishes while it waits for a permission answer, before the run starts.
    static let waitingStatus = "WAITING"

    /// Whether the host has yet to start the run, so this result carries only `permissionSteps` and `locationAuthorization`.
    var isWaiting: Bool { status == Self.waitingStatus }

    /// The result the host publishes while it waits for a permission answer.
    static var waiting: RadarE2EResult {
        RadarE2EResult(status: waitingStatus, userIdMatches: false, foreground: nil, source: nil, trackRequestCount: 0, failure: nil)
    }

    /// An event in a track response. A geofence event names its geofence.
    struct Event: Codable {
        let type: String?
        let geofenceExternalId: String?
    }

    /// One logged track exchange: the request the SDK sent and what its response said.
    struct Track: Codable {
        let userIdMatches: Bool
        let foreground: Bool?
        let source: String?
        let latitude: Double?
        let longitude: Double?
        let accuracy: Double?
        /// How old the location was when the SDK sent it, in milliseconds.
        let updatedAtMsDiff: Double?
        /// The request's `stopped`: what the SDK sent. Nil when the SDK did not log the params.
        let requestStopped: Bool?
        /// Nil until the SDK logs the response.
        let statusCode: Int?
        /// The response's events. Nil until the SDK logs a response that carries them.
        let events: [Event]?
        /// The response's `user.stopped`. Nil until the SDK logs a response that carries it.
        let stopped: Bool?
        /// The response's `user.updatedAt` in milliseconds since 1970: the timestamp the server measures dwell from. Nil until the SDK logs a response that carries it.
        let userUpdatedAtMs: Int?
        /// The external IDs of the response's `user.geofences`. Nil until the SDK logs a response that carries them.
        let geofences: [String]?
    }

    /// One region the app monitors. The center and radius are nil for a region that isn't circular, such as a beacon region.
    struct Region: Codable {
        let identifier: String
        let latitude: Double?
        let longitude: Double?
        let radius: Double?
    }

    /// The host's record of a command it ran.
    struct CommandAck: Codable, Equatable {
        let command: RadarE2ECommand
        /// The track requests the SDK had logged when the command ran. Tracks at this index and later came after it.
        let trackRequestCount: Int
        /// The host's `elapsed` when the command ran, so a test times a window from the command, not from the snapshot that first showed its ack. Nil in a result from before the host recorded it.
        var elapsed: Double?
    }

    /// The ack of `command` when it is the one at position `count`, the number of acks the test had seen when it sent it.
    func ack(of command: RadarE2ECommand, after count: Int) -> CommandAck? {
        guard let commands, commands.indices.contains(count), commands[count].command == command else { return nil }
        return commands[count]
    }

    /// The tracks the SDK sent from its timer (BACKGROUND_LOCATION), among those logged after the first `requestCount` track requests. A region event's track isn't one.
    func timerTracks(after requestCount: Int) -> [Track] {
        (tracks ?? []).dropFirst(requestCount).filter { $0.source == "BACKGROUND_LOCATION" }
    }

    /// The timer tracks logged after the first `requestCount` track requests that have a response and that the SDK sent as moving (`requestStopped == false`).
    func movingTimerTracks(after requestCount: Int) -> [Track] {
        timerTracks(after: requestCount).filter { $0.statusCode != nil && $0.requestStopped == false }
    }

    static func failed(_ message: String, useSwiftLocationManager: Bool? = nil, locationEvents: [String]? = nil) -> RadarE2EResult {
        RadarE2EResult(
            status: "FAILED", userIdMatches: false, foreground: nil, source: nil, trackRequestCount: 0, failure: message,
            useSwiftLocationManager: useSwiftLocationManager, locationEvents: locationEvents)
    }
}

extension [RadarE2EResult.Track] {
    /// Positions of BACKGROUND_LOCATION tracks whose fix (`userUpdatedAtMs`) came less than `minimumGap` seconds after the previous one's, or that carry none.
    /// A second timer, or a fix sent twice, shows up here.
    func timerTracksTooClose(minimumGap: TimeInterval) -> [Int] {
        var previousMs: Int?
        var tooClose: [Int] = []
        for (index, track) in enumerated() where track.source == "BACKGROUND_LOCATION" {
            guard let updatedAtMs = track.userUpdatedAtMs else {
                tooClose.append(index)
                continue
            }
            if let previousMs, Double(updatedAtMs - previousMs) < minimumGap * 1000 {
                tooClose.append(index)
            }
            previousMs = updatedAtMs
        }
        return tooClose
    }
}
