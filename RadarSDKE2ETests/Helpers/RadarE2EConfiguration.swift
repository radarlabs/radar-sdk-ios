import CoreLocation
import Foundation

/// A geofence the movement tests expect on the staging test project. It is made by hand: see "Movement fixtures" in the README.
struct RadarE2EGeofenceSpec {
    let externalId: String
    /// Its longitude is the fixture location's.
    let latitude: Double
    /// Metres.
    let radius: Double
    /// Minutes. Nil means the geofence has none.
    let dwellThreshold: Double?
    let stopDetection: Bool

    var center: CLLocation { CLLocation(latitude: latitude, longitude: RadarE2EConfiguration.location.coordinate.longitude) }

    /// The two points of a short walk south across this geofence's north edge: `margin` metres outside it, then `margin` metres inside. `margin` must be less than the radius.
    func entryCrossing(margin: CLLocationDistance) -> [CLLocation] {
        [center.south(by: -(radius + margin)), center.south(by: -(radius - margin))]
    }

    /// The two points of a short walk south across this geofence's south edge: `margin` metres inside it, then `margin` metres outside. `margin` must be less than the radius.
    func exitCrossing(margin: CLLocationDistance) -> [CLLocation] {
        [center.south(by: radius - margin), center.south(by: radius + margin)]
    }
}

extension RadarE2EGeofenceSpec {
    /// The most a server centre may differ from the spec's. The SDK registers the server's centre, and `regionsWithWrongRadius(in:)` lets a region's radius differ by as much.
    static let centerTolerance: CLLocationDistance = 1

    /// Whether `regions` hold the SDK's synced region for this geofence: a `radar_geofence_` region centred within `centerTolerance` of it, whatever its radius.
    func isMonitored(in regions: [RadarE2EResult.Region]) -> Bool {
        !syncedRegions(in: regions).isEmpty
    }

    /// The synced regions centred on this geofence whose radius is missing or differs from its radius by more than `centerTolerance`.
    func regionsWithWrongRadius(in regions: [RadarE2EResult.Region]) -> [RadarE2EResult.Region] {
        syncedRegions(in: regions).filter { region in region.radius.map { abs($0 - radius) > Self.centerTolerance } ?? true }
    }

    private func syncedRegions(in regions: [RadarE2EResult.Region]) -> [RadarE2EResult.Region] {
        regions.filter { region in
            guard region.identifier.hasPrefix("radar_geofence_"), let latitude = region.latitude, let longitude = region.longitude else { return false }
            return CLLocation(latitude: latitude, longitude: longitude).distance(from: center) <= Self.centerTolerance
        }
    }
}

extension CLLocation {
    /// A location `meters` south of this one, on the same longitude. A negative distance goes north.
    func south(by meters: CLLocationDistance) -> CLLocation {
        let metersPerDegree = distance(from: CLLocation(latitude: coordinate.latitude - 1, longitude: coordinate.longitude))
        return CLLocation(latitude: coordinate.latitude - meters / metersPerDegree, longitude: coordinate.longitude)
    }
}

struct RadarE2EConfiguration {
    let baseURL: URL
    let publishableKey: String
    let userID: String

    static let location = CLLocation(latitude: 40.78382, longitude: -73.97536)

    /// The external ID of the one trip a run starts. The host and the UI test both derive it, so runs never share a trip.
    static func tripExternalId(userID: String) -> String { "trip-" + userID }

    init(environment: [String: String] = ProcessInfo.processInfo.environment) throws {
        guard let rawURL = environment["RADAR_E2E_BASE_URL"], let baseURL = URL(string: rawURL) else {
            throw ConfigurationError.invalidBaseURL
        }
        guard let publishableKey = environment["RADAR_E2E_PUBLISHABLE_KEY"] else {
            throw ConfigurationError.invalidPublishableKey
        }
        let isLoopback = baseURL.host == "localhost" || baseURL.host == "127.0.0.1"
        guard baseURL.host != nil, baseURL.scheme == "https" || (baseURL.scheme == "http" && isLoopback),
            baseURL.path.isEmpty || baseURL.path == "/", baseURL.query == nil, baseURL.fragment == nil,
            baseURL.user == nil, baseURL.password == nil
        else {
            throw ConfigurationError.invalidBaseURL
        }
        guard publishableKey.hasPrefix("prj_test_pk_"), publishableKey.count > "prj_test_pk_".count else {
            throw ConfigurationError.invalidPublishableKey
        }
        guard let userID = environment[RadarE2EEnvironment.userID], !userID.isEmpty else {
            throw ConfigurationError.missingUserID
        }
        self.baseURL = baseURL
        self.publishableKey = publishableKey
        self.userID = userID
    }

    private enum ConfigurationError: LocalizedError {
        case invalidBaseURL
        case invalidPublishableKey
        case missingUserID

        var errorDescription: String? {
            switch self {
            case .invalidBaseURL: "RADAR_E2E_BASE_URL must be an HTTPS origin or a loopback HTTP origin."
            case .invalidPublishableKey: "Set RADAR_E2E_PUBLISHABLE_KEY to a test publishable key."
            case .missingUserID: "Set \(RadarE2EEnvironment.userID) to the user ID the UI test generated."
            }
        }
    }
}

/// The movement geofences. All sit south of the fixture on its longitude, more than 1.2 km away, so the SDK's 1,000 m nearby sync never sees them from the fixture.
extension RadarE2EConfiguration {
    static let movementTag = "e2e-movement"
    static let entryExit = RadarE2EGeofenceSpec(externalId: "entry-exit", latitude: 40.77211, radius: 100, dwellThreshold: nil, stopDetection: false)
    static let overlapA = RadarE2EGeofenceSpec(externalId: "overlap-a", latitude: 40.76536, radius: 150, dwellThreshold: nil, stopDetection: false)
    static let overlapB = RadarE2EGeofenceSpec(externalId: "overlap-b", latitude: 40.76401, radius: 150, dwellThreshold: nil, stopDetection: false)
    static let dwellStop = RadarE2EGeofenceSpec(externalId: "dwell-stop", latitude: 40.75770, radius: 100, dwellThreshold: 0.25, stopDetection: true)

    static let movementGeofences = [entryExit, overlapA, overlapB, dwellStop]
    /// Where the nearby-sync journey stands, in order, and the movement geofences the server's 1,000 m nearby sync returns there. The server keeps the geofences whose edge is within 1,000 m of the fix.
    static let nearbySyncStops: [(location: CLLocation, synced: Set<String>)] = [
        (location, []),
        (entryExit.center, [entryExit.externalId, overlapA.externalId, overlapB.externalId]),
        (overlapA.center.south(by: 75), Set(movementGeofences.map(\.externalId))),
    ]
}
