import Foundation

/// Environment variables a UI test sets to tell the host app what to run.
enum RadarE2EEnvironment {
    static let scenario = "RADAR_E2E_SCENARIO"
    static let permissionRequest = "RADAR_E2E_PERMISSION_REQUEST"
    /// The JSON-encoded `RadarE2ETrackOnceForm`. When absent, the host runs `.plain`.
    static let trackOnceForm = "RADAR_E2E_TRACK_ONCE_FORM"
}

/// A journey the host app can run, named by `RadarE2EEnvironment.scenario`.
enum RadarE2EScenario: String {
    case trackOnce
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

    static func failed(_ message: String) -> RadarE2EResult {
        RadarE2EResult(status: "FAILED", userIdMatches: false, foreground: nil, source: nil, trackRequestCount: 0, failure: message)
    }
}
