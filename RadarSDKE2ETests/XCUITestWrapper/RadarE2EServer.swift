import CoreLocation
import Foundation

/// A geofence as `GET /v1/geofences/:tag/:externalId` returns it. The fields the fixture check reads.
struct RadarE2EServerGeofence: Decodable {
    /// A geofence that omits it counts as enabled.
    let enabled: Bool?
    let geometryCenter: RadarE2EGeoJSONPoint?
    /// Metres.
    let geometryRadius: Double?
    /// Minutes.
    let dwellThreshold: Double?
    let stopDetection: Bool?
}

/// A user as `GET /v1/users/:userId` returns it. The fields the post-journey check reads.
struct RadarE2EServerUser: Decodable {
    struct Geofence: Decodable {
        let tag: String?
        let externalId: String?
    }

    let userId: String?
    let location: RadarE2EGeoJSONPoint?
    let stopped: Bool?
    /// The location source of the user's last track, such as `GEOFENCE_EXIT`.
    let source: String?
    /// ISO 8601 text: when the server dated the user's last track. Compare it through `updatedAtMs`.
    let updatedAt: String?
    let geofences: [Geofence]?

    /// `updatedAt` in milliseconds since 1970. Nil when it is missing or isn't a timestamp.
    var updatedAtMs: Int? { RadarE2EServerTimestamp.milliseconds(updatedAt) }
}

/// A trip as `GET /v1/trips/:tripId` returns it. The fields the post-journey check reads.
struct RadarE2EServerTrip: Decodable {
    let userId: String?
    let status: String?
    /// Set for a trip with one destination. A trip with several names them in its legs.
    let destinationGeofenceExternalId: String?
    let legs: [RadarE2EServerTripLeg]?
}

/// One leg of a trip with several destinations.
struct RadarE2EServerTripLeg: Decodable {
    struct Destination: Decodable {
        let source: Source?
    }

    struct Source: Decodable {
        let data: Geofence?
    }

    struct Geofence: Decodable {
        let externalId: String?
    }

    let status: String?
    let destination: Destination?
    /// ISO 8601 text.
    let arrivedAt: String?
    /// ISO 8601 text.
    let completedAt: String?
}

/// Why a read of the staging test project failed. Each case carries the route template, never the key, the host or an ID from the path.
enum RadarE2EServerError: LocalizedError, Equatable {
    case notFound(route: String)
    /// The server answered 401 or 403.
    case keyRejected(route: String, statusCode: Int)
    case unexpectedStatus(route: String, statusCode: Int)
    case undecodable(route: String)
    case transport(route: String, code: URLError.Code)

    var errorDescription: String? {
        switch self {
        case .notFound(let route): "\(route) returned 404."
        case .keyRejected(let route, let statusCode): "\(route) returned \(statusCode): the secret key was rejected."
        case .unexpectedStatus(let route, let statusCode): "\(route) returned \(statusCode)."
        case .undecodable(let route): "\(route) returned a body that did not decode."
        case .transport(let route, let code): "\(route) failed with URL error code \(code.rawValue)."
        }
    }
}

/// Reads the staging test project with its secret key. The key lives only in the UI test process, never in the host app.
///
/// Errors name the route template, never the key, the host or an ID from the path.
struct RadarE2EServer {
    private static let requestTimeout: TimeInterval = 10
    private static let pathComponentAllowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))
    private let baseURL: URL
    private let secretKey: String
    private let session: URLSession

    init(baseURL: URL, secretKey: String, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.secretKey = secretKey
        self.session = session
    }

    func fetchGeofence(tag: String, externalId: String) throws -> RadarE2EServerGeofence {
        struct Body: Decodable { let geofence: RadarE2EServerGeofence }
        let body: Body = try get(route: "GET /v1/geofences/:tag/:externalId", path: ["v1", "geofences", tag, externalId])
        return body.geofence
    }

    /// Nil when the staging project has `spec` as expected. A geofence that is gone or edited gives the `Staging fixtures missing:` text, and any other failure is thrown.
    func fixtureMismatch(_ spec: RadarE2EGeofenceSpec, tag: String) throws -> String? {
        do {
            return spec.mismatch(with: try fetchGeofence(tag: tag, externalId: spec.externalId))
        } catch RadarE2EServerError.notFound {
            return "Staging fixtures missing: \(spec.externalId) was not found."
        }
    }

    func fetchUser(_ userId: String) throws -> RadarE2EServerUser {
        struct Body: Decodable { let user: RadarE2EServerUser }
        let body: Body = try get(route: "GET /v1/users/:userId", path: ["v1", "users", userId])
        return body.user
    }

    func fetchTrip(_ externalId: String) throws -> RadarE2EServerTrip {
        struct Body: Decodable { let trip: RadarE2EServerTrip }
        let body: Body = try get(route: "GET /v1/trips/:tripId", path: ["v1", "trips", externalId])
        return body.trip
    }

    private func get<Body: Decodable>(route: String, path: [String]) throws -> Body {
        let encodedPath = path.map { $0.addingPercentEncoding(withAllowedCharacters: Self.pathComponentAllowed) ?? $0 }.joined(separator: "/")
        guard let url = URL(string: "/" + encodedPath, relativeTo: baseURL)?.absoluteURL else {
            throw RadarE2EServerError.transport(route: route, code: .badURL)
        }
        var request = URLRequest(url: url, timeoutInterval: Self.requestTimeout)
        request.setValue(secretKey, forHTTPHeaderField: "Authorization")

        // shortcut: blocks the calling thread, because XCTWaiter.wait is noasync and the UI tests stay synchronous. Upgrade if they go async.
        let reply = Reply()
        let done = DispatchSemaphore(value: 0)
        session.dataTask(with: request) { data, response, error in
            reply.data = data
            reply.response = response as? HTTPURLResponse
            reply.error = error
            done.signal()
        }.resume()
        done.wait()

        guard let response = reply.response else {
            throw RadarE2EServerError.transport(route: route, code: (reply.error as? URLError)?.code ?? .badServerResponse)
        }
        switch response.statusCode {
        case 200: break
        case 404: throw RadarE2EServerError.notFound(route: route)
        case 401, 403: throw RadarE2EServerError.keyRejected(route: route, statusCode: response.statusCode)
        default: throw RadarE2EServerError.unexpectedStatus(route: route, statusCode: response.statusCode)
        }
        do {
            return try JSONDecoder().decode(Body.self, from: reply.data ?? Data())
        } catch {
            throw RadarE2EServerError.undecodable(route: route)
        }
    }

    /// What the data task handed back. The semaphore orders its write before the read.
    private final class Reply: @unchecked Sendable {
        var data: Data?
        var response: HTTPURLResponse?
        var error: Error?
    }
}

extension RadarE2EGeofenceSpec {
    /// Nil when the server's geofence matches this spec. Otherwise names what doesn't, in text that starts `Staging fixtures missing:`: a disabled geofence, or the first field that differs.
    /// A `stopDetection` the server omits reads as false.
    func mismatch(with geofence: RadarE2EServerGeofence) -> String? {
        func text<T>(_ value: T?) -> String { value.map { "\($0)" } ?? "missing" }
        func differs(_ field: String, _ detail: String) -> String { "Staging fixtures missing: \(externalId) \(field) was \(detail)." }
        if geofence.enabled == false {
            return "Staging fixtures missing: \(externalId) is disabled."
        }
        if geofence.dwellThreshold != dwellThreshold {
            return differs("dwellThreshold", "\(text(geofence.dwellThreshold)), not \(text(dwellThreshold))")
        }
        if (geofence.stopDetection ?? false) != stopDetection {
            return differs("stopDetection", "\(!stopDetection), not \(stopDetection)")
        }
        if geofence.geometryRadius != radius {
            return differs("geometryRadius", "\(text(geofence.geometryRadius)), not \(radius)")
        }
        guard let coordinates = geofence.geometryCenter?.coordinates, coordinates.count == 2 else {
            return differs("geometryCenter", "missing")
        }
        let metresOff = CLLocation(latitude: coordinates[1], longitude: coordinates[0]).distance(from: center)
        return metresOff > Self.centerTolerance ? differs("geometryCenter", "\(Int(metresOff.rounded())) m from the spec, not within \(Int(Self.centerTolerance)) m") : nil
    }
}

extension RadarE2EServerUser {
    /// Nil when this is the user `userId`, within `within` metres of `near`, stopped as `stopped` says (nil skips the check), last tracked from one of `sources` (nil skips the check), and in exactly the geofences `geofences` (external IDs) among those tagged `RadarE2EConfiguration.movementTag`.
    /// Otherwise names the first field that isn't. Text never includes the user ID.
    func mismatch(
        userId expectedUserId: String, near: CLLocation, within: CLLocationDistance, stopped expectedStopped: Bool?, sources: Set<String>? = nil,
        geofences expected: Set<String>
    ) -> String? {
        let tag = RadarE2EConfiguration.movementTag
        guard userId == expectedUserId else { return "user.userId was not this run's user ID." }
        guard let coordinates = location?.coordinates, coordinates.count == 2 else { return "user.location was missing." }
        let metresOff = CLLocation(latitude: coordinates[1], longitude: coordinates[0]).distance(from: near)
        guard metresOff <= within else { return "user.location was \(Int(metresOff.rounded())) m from the expected location, not within \(Int(within)) m." }
        if let expectedStopped, stopped != expectedStopped {
            return "user.stopped was \(stopped.map { "\($0)" } ?? "missing"), not \(expectedStopped)."
        }
        if let sources, !(source.map(sources.contains) ?? false) {
            return "user.source was \(source ?? "missing"), not one of \(sources.sorted())."
        }
        let seen = Set((geofences ?? []).filter { $0.tag == tag }.compactMap(\.externalId))
        guard seen == expected else { return "user.geofences with tag \(tag) were \(seen.sorted()), not \(expected.sorted())." }
        return nil
    }

    /// Nil when the user's `updatedAt` is at or after `minimumMs` (milliseconds since 1970): the server has stored the track the caller waited on, or a later one.
    /// Otherwise names how it falls short, so a replica that hasn't seen that track can't pass.
    func staleness(notBeforeMs minimumMs: Int) -> String? {
        guard let updatedAtMs else { return "user.updatedAt was missing or not a timestamp." }
        return updatedAtMs >= minimumMs ? nil : "user.updatedAt was \(minimumMs - updatedAtMs) ms before the track the test waited on."
    }
}

extension RadarE2EServerTrip {
    /// Nil when this trip belongs to `expectedUserId`, has the status `expectedStatus`, and goes to the geofence `destination` (nil for a trip with legs). Otherwise names the first field that differs, never the user ID.
    func mismatch(userId expectedUserId: String, status expectedStatus: String, destination: String?) -> String? {
        guard userId == expectedUserId else { return "trip.userId was not this run's user ID." }
        guard status == expectedStatus else { return "trip.status was \(status ?? "missing"), not \(expectedStatus)." }
        guard destinationGeofenceExternalId == destination else {
            return "trip.destinationGeofenceExternalId was \(destinationGeofenceExternalId ?? "missing"), not \(destination ?? "missing")."
        }
        return nil
    }

    /// Nil when the legs go to exactly `destinations` in that order, and each one arrived and completed before the next arrived.
    func legsMismatch(completedInOrder destinations: [String]) -> String? {
        let legs = legs ?? []
        let seen = legs.map { "\($0.destination?.source?.data?.externalId ?? "no geofence") \($0.status ?? "no status")" }
        let expected = destinations.map { "\($0) completed" }
        guard seen == expected else { return "trip.legs were \(seen), not \(expected)." }
        let times = legs.flatMap { [$0.arrivedAt, $0.completedAt] }
        let milliseconds = times.compactMap(RadarE2EServerTimestamp.milliseconds)
        guard milliseconds.count == times.count, zip(milliseconds, milliseconds.dropFirst()).allSatisfy(<) else {
            return "trip.legs did not arrive and complete one after another: arrivedAt and completedAt of each were \(times.map { $0 ?? "missing" })."
        }
        return nil
    }
}
