import Foundation

/// The steps the host took to get its location permission, in order. The host publishes them, so a UI test that times out can say what the host did.
struct RadarE2EPermissionFlow {
    /// Each step as `<seconds since launch, to a tenth> s <event>`, such as `0.3 s requested whenInUse`.
    private(set) var steps: [String] = []

    mutating func record(_ event: String, atSeconds seconds: TimeInterval) {
        steps.append("\(String(format: "%.1f", seconds)) s \(event)")
    }
}
