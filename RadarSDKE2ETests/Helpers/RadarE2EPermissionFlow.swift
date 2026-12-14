import CoreLocation
import Foundation

/// The steps the host took to get its location permission, in order. The host publishes them, so a UI test that times out can say what the host did.
struct RadarE2EPermissionFlow {
    /// How long the host waits between requests while the authorization status stays `.notDetermined`.
    static let reaskIntervalSeconds = 3

    /// What the host does when a re-ask timer fires.
    enum Reask {
        /// Request authorization again.
        case ask
        /// The scene isn't active, and iOS drops a request made then. Check again on the next tick.
        case wait
        /// The status changed or the run started, so there is nothing left to ask.
        case stop
    }

    /// Each step as `<seconds since launch, to a tenth> s <event>`, such as `0.3 s requested whenInUse`.
    private(set) var steps: [String] = []

    mutating func record(_ event: String, atSeconds seconds: TimeInterval) {
        steps.append("\(String(format: "%.1f", seconds)) s \(event)")
    }

    /// A request made while the prompt is already showing does nothing, so asking again is safe.
    static func reask(status: CLAuthorizationStatus, sceneActive: Bool, runStarted: Bool) -> Reask {
        guard !runStarted, status == .notDetermined else { return .stop }
        return sceneActive ? .ask : .wait
    }
}
