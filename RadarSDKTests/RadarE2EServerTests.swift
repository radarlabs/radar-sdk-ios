import CoreLocation
import XCTest

/// Answers every request with the current reply and records the requests, so a test sees what `RadarE2EServer` sent.
private final class StubURLProtocol: URLProtocol {
    enum Reply {
        case response(statusCode: Int, body: String)
        case failure(URLError.Code)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var reply = Reply.response(statusCode: 200, body: "{}")
    nonisolated(unsafe) private static var sent: [URLRequest] = []

    static func answer(with reply: Reply) {
        lock.withLock {
            self.reply = reply
            sent = []
        }
    }

    static var requests: [URLRequest] {
        lock.withLock { sent }
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let reply = Self.lock.withLock {
            Self.sent.append(request)
            return Self.reply
        }
        switch reply {
        case .response(let statusCode, let body):
            let response = HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: "1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }

    override func stopLoading() {}
}

final class RadarE2EServerTests: XCTestCase {  // swiftlint:disable:this type_body_length
    private static let baseURL = URL(string: "https://api.example.com")!
    private static let secretKey = "stub-secret-key"
    private static let geofenceRoute = "GET /v1/geofences/:tag/:externalId"
    private static let userRoute = "GET /v1/users/:userId"
    private static let geofenceBody = """
        {"meta":{"code":200},"geofence":{"externalId":"entry-exit","tag":"e2e-movement","type":"circle",\
        "geometryCenter":{"type":"Point","coordinates":[-73.97536,40.77211]},"geometryRadius":100,"dwellThreshold":0.25,"stopDetection":true}}
        """

    private static let userBody = """
        {"meta":{"code":200},"user":{"userId":"ios-e2e-1","location":{"type":"Point","coordinates":[-73.97536,40.78382]},\
        "geofences":[{"externalId":"overlap-a","tag":"e2e-movement"},{"externalId":"overlap-b","tag":"e2e-movement"},{"externalId":"other","tag":"elsewhere"}]}}
        """

    override func setUp() {
        super.setUp()
        StubURLProtocol.answer(with: .response(statusCode: 200, body: Self.geofenceBody))
    }

    private func makeServer() -> RadarE2EServer {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return RadarE2EServer(baseURL: Self.baseURL, secretKey: Self.secretKey, session: URLSession(configuration: configuration))
    }

    private static let plainSpec = RadarE2EGeofenceSpec(externalId: "entry-exit", latitude: 40.77211, radius: 100, dwellThreshold: nil, stopDetection: false)
    private static let dwellSpec = RadarE2EGeofenceSpec(externalId: "dwell-stop", latitude: 40.75770, radius: 100, dwellThreshold: 0.25, stopDetection: true)

    /// A server geofence at the `plainSpec` centre unless a parameter says otherwise.
    private func serverGeofence(
        latitude: Double = 40.77211, radius: Double? = 100, dwellThreshold: Double? = nil, stopDetection: Bool? = false, enabled: Bool? = nil
    ) -> RadarE2EServerGeofence {
        RadarE2EServerGeofence(
            enabled: enabled, geometryCenter: RadarE2EGeoJSONPoint(coordinates: [-73.97536, latitude]), geometryRadius: radius,
            dwellThreshold: dwellThreshold, stopDetection: stopDetection)
    }

    private static let fixtureLocation = CLLocation(latitude: 40.78382, longitude: -73.97536)

    /// A server user at the fixture, in no geofence, unless a parameter says otherwise.
    private func serverUser(
        userId: String? = "ios-e2e-1", latitude: Double? = 40.78382, stopped: Bool? = nil, updatedAt: String? = nil,
        geofences: [(tag: String, externalId: String)] = []
    ) -> RadarE2EServerUser {
        RadarE2EServerUser(
            userId: userId, location: latitude.map { RadarE2EGeoJSONPoint(coordinates: [-73.97536, $0]) }, stopped: stopped, updatedAt: updatedAt,
            geofences: geofences.map { RadarE2EServerUser.Geofence(tag: $0.tag, externalId: $0.externalId) })
    }

    private func mismatch(of user: RadarE2EServerUser, stopped: Bool? = nil, geofences: Set<String> = []) -> String? {
        user.mismatch(userId: "ios-e2e-1", near: Self.fixtureLocation, within: 100, stopped: stopped, geofences: geofences, tag: "e2e-movement")
    }

    func testFetchGeofenceSendsSecretKeyToTagAndExternalIdPath() throws {
        _ = try makeServer().fetchGeofence(tag: "e2e-movement", externalId: "entry-exit")

        let sent = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(sent.url?.absoluteString, "https://api.example.com/v1/geofences/e2e-movement/entry-exit")
        XCTAssertEqual(sent.httpMethod, "GET")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), Self.secretKey)
    }

    func testFetchGeofencePercentEncodesPathComponents() throws {
        _ = try makeServer().fetchGeofence(tag: "e2e movement", externalId: "a/b?c")

        XCTAssertEqual(StubURLProtocol.requests.first?.url?.absoluteString, "https://api.example.com/v1/geofences/e2e%20movement/a%2Fb%3Fc")
    }

    func testFetchGeofenceSendsRequestWithTenSecondTimeout() throws {
        _ = try makeServer().fetchGeofence(tag: "e2e-movement", externalId: "entry-exit")

        XCTAssertEqual(StubURLProtocol.requests.first?.timeoutInterval, 10)
    }

    func testFetchGeofenceThrowsFixtureMissingOn404() {
        StubURLProtocol.answer(with: .response(statusCode: 404, body: #"{"meta":{"code":404}}"#))

        XCTAssertThrowsError(try makeServer().fetchGeofence(tag: "e2e-movement", externalId: "entry-exit")) {
            XCTAssertEqual($0 as? RadarE2EServerError, .notFound(route: Self.geofenceRoute))
        }
    }

    func testFetchThrowsKeyRejectedOn401() {
        StubURLProtocol.answer(with: .response(statusCode: 401, body: "{}"))

        XCTAssertThrowsError(try makeServer().fetchGeofence(tag: "e2e-movement", externalId: "entry-exit")) {
            XCTAssertEqual($0 as? RadarE2EServerError, .keyRejected(route: Self.geofenceRoute, statusCode: 401))
        }
    }

    func testFetchThrowsKeyRejectedOn403() {
        StubURLProtocol.answer(with: .response(statusCode: 403, body: "{}"))

        XCTAssertThrowsError(try makeServer().fetchGeofence(tag: "e2e-movement", externalId: "entry-exit")) {
            XCTAssertEqual($0 as? RadarE2EServerError, .keyRejected(route: Self.geofenceRoute, statusCode: 403))
        }
    }

    func testFetchThrowsUnexpectedStatusOn500() {
        StubURLProtocol.answer(with: .response(statusCode: 500, body: "{}"))

        XCTAssertThrowsError(try makeServer().fetchGeofence(tag: "e2e-movement", externalId: "entry-exit")) {
            XCTAssertEqual($0 as? RadarE2EServerError, .unexpectedStatus(route: Self.geofenceRoute, statusCode: 500))
        }
    }

    func testFetchThrowsUndecodableWhenSuccessBodyHasNoGeofence() {
        StubURLProtocol.answer(with: .response(statusCode: 200, body: #"{"meta":{"code":200}}"#))

        XCTAssertThrowsError(try makeServer().fetchGeofence(tag: "e2e-movement", externalId: "entry-exit")) {
            XCTAssertEqual($0 as? RadarE2EServerError, .undecodable(route: Self.geofenceRoute))
        }
    }

    func testFetchUserDecodesLocationAndGeofences() throws {
        StubURLProtocol.answer(with: .response(statusCode: 200, body: Self.userBody))

        let user = try makeServer().fetchUser("ios-e2e-1")

        XCTAssertEqual(user.userId, "ios-e2e-1")
        XCTAssertEqual(user.location?.coordinates, [-73.97536, 40.78382])
        XCTAssertEqual(user.geofences?.map(\.externalId), ["overlap-a", "overlap-b", "other"])
        XCTAssertEqual(user.geofences?.map(\.tag), ["e2e-movement", "e2e-movement", "elsewhere"])
    }

    func testFetchUserDecodesStopped() throws {
        StubURLProtocol.answer(with: .response(statusCode: 200, body: #"{"meta":{"code":200},"user":{"userId":"ios-e2e-1","stopped":true}}"#))

        XCTAssertEqual(try makeServer().fetchUser("ios-e2e-1").stopped, true)
    }

    func testFetchUserDecodesUpdatedAt() throws {
        StubURLProtocol.answer(
            with: .response(statusCode: 200, body: #"{"meta":{"code":200},"user":{"userId":"ios-e2e-1","updatedAt":"2026-01-02T03:04:05.678Z"}}"#))

        XCTAssertEqual(try makeServer().fetchUser("ios-e2e-1").updatedAtMs, 1_767_323_045_678)
    }

    func testFetchUserSendsSecretKeyToUserIdPath() throws {
        StubURLProtocol.answer(with: .response(statusCode: 200, body: Self.userBody))

        _ = try makeServer().fetchUser("ios-e2e-1")

        let sent = try XCTUnwrap(StubURLProtocol.requests.first)
        XCTAssertEqual(sent.url?.absoluteString, "https://api.example.com/v1/users/ios-e2e-1")
        XCTAssertEqual(sent.value(forHTTPHeaderField: "Authorization"), Self.secretKey)
    }

    func testFetchErrorTextNamesRouteTemplateNeverKeyHostOrUserId() {
        let replies: [StubURLProtocol.Reply] = [
            .response(statusCode: 404, body: "{}"), .response(statusCode: 401, body: "{}"), .response(statusCode: 500, body: "{}"),
            .response(statusCode: 200, body: "{}"), .failure(.timedOut),
        ]
        for reply in replies {
            StubURLProtocol.answer(with: reply)
            XCTAssertThrowsError(try makeServer().fetchUser("ios-e2e-private-id"), "\(reply)") { error in
                let text = error.localizedDescription
                XCTAssertTrue(text.contains(Self.userRoute), "\(reply): \(text)")
                for secret in [Self.secretKey, "api.example.com", "ios-e2e-private-id"] {
                    XCTAssertFalse(text.contains(secret), "\(reply) leaked a value")
                }
            }
        }
    }

    func testFetchThrowsTransportWhenRequestFails() {
        StubURLProtocol.answer(with: .failure(.notConnectedToInternet))

        XCTAssertThrowsError(try makeServer().fetchGeofence(tag: "e2e-movement", externalId: "entry-exit")) {
            XCTAssertEqual($0 as? RadarE2EServerError, .transport(route: Self.geofenceRoute, code: .notConnectedToInternet))
        }
    }

    func testGeofenceSpecMatchesServerGeofence() {
        XCTAssertNil(Self.plainSpec.mismatch(with: serverGeofence()))
        XCTAssertNil(
            Self.dwellSpec.mismatch(
                with: RadarE2EServerGeofence(
                    enabled: nil, geometryCenter: RadarE2EGeoJSONPoint(coordinates: [-73.97536, 40.75770]),
                    geometryRadius: 100, dwellThreshold: 0.25, stopDetection: true)))
    }

    func testGeofenceSpecNamesGeofenceWhenDisabled() {
        XCTAssertEqual(Self.plainSpec.mismatch(with: serverGeofence(enabled: false)), "Staging fixtures missing: entry-exit is disabled.")
    }

    func testGeofenceSpecTreatsMissingEnabledAsEnabled() {
        XCTAssertNil(Self.plainSpec.mismatch(with: serverGeofence(enabled: nil)))
        XCTAssertNil(Self.plainSpec.mismatch(with: serverGeofence(enabled: true)))
    }

    func testGeofenceSpecEntryCrossingWalksSouthFromOutsideItsNorthEdgeToInside() {
        let crossing = Self.plainSpec.entryCrossing(margin: 50)

        XCTAssertEqual(crossing[0].distance(from: Self.plainSpec.center), 150, accuracy: 0.5)
        XCTAssertEqual(crossing[1].distance(from: Self.plainSpec.center), 50, accuracy: 0.5)
        XCTAssertGreaterThan(crossing[0].coordinate.latitude, crossing[1].coordinate.latitude)
        XCTAssertGreaterThan(crossing[1].coordinate.latitude, Self.plainSpec.center.coordinate.latitude)
    }

    func testGeofenceSpecExitCrossingWalksSouthFromInsideItsSouthEdgeToOutside() {
        let crossing = Self.plainSpec.exitCrossing(margin: 50)

        XCTAssertEqual(crossing[0].distance(from: Self.plainSpec.center), 50, accuracy: 0.5)
        XCTAssertEqual(crossing[1].distance(from: Self.plainSpec.center), 150, accuracy: 0.5)
        XCTAssertLessThan(crossing[0].coordinate.latitude, Self.plainSpec.center.coordinate.latitude)
        XCTAssertGreaterThan(crossing[0].coordinate.latitude, crossing[1].coordinate.latitude)
    }

    func testMovementCrossingsEnterAndLeaveEachGeofenceOnlyAcrossItsOwnEdge() {
        let geofences = [RadarE2EConfiguration.entryExit, RadarE2EConfiguration.overlapA, RadarE2EConfiguration.overlapB, RadarE2EConfiguration.dwellStop]
        func geofencesAround(_ location: CLLocation) -> [String] {
            geofences.filter { $0.center.distance(from: location) < $0.radius }.map(\.externalId)
        }
        // Each crossing ends in the same geofences the next one starts in, so a jump between them neither enters nor leaves one.
        XCTAssertEqual(RadarE2EConfiguration.entryExit.entryCrossing(margin: 50).map(geofencesAround), [[], ["entry-exit"]])
        XCTAssertEqual(RadarE2EConfiguration.entryExit.exitCrossing(margin: 50).map(geofencesAround), [["entry-exit"], []])
        XCTAssertEqual(RadarE2EConfiguration.overlapA.entryCrossing(margin: 50).map(geofencesAround), [[], ["overlap-a"]])
        XCTAssertEqual(RadarE2EConfiguration.overlapB.entryCrossing(margin: 50).map(geofencesAround), [["overlap-a"], ["overlap-a", "overlap-b"]])
        XCTAssertEqual(RadarE2EConfiguration.overlapA.exitCrossing(margin: 50).map(geofencesAround), [["overlap-a", "overlap-b"], ["overlap-b"]])
        XCTAssertEqual(RadarE2EConfiguration.overlapB.exitCrossing(margin: 50).map(geofencesAround), [["overlap-b"], []])
    }

    func testGeofenceSpecNamesStopDetectionWhenItDiffers() {
        XCTAssertEqual(
            Self.plainSpec.mismatch(with: serverGeofence(stopDetection: true)), "Staging fixtures missing: entry-exit stopDetection was true, not false.")
    }

    func testGeofenceSpecNamesDwellThresholdWhenItDiffers() {
        let server = RadarE2EServerGeofence(
            enabled: nil, geometryCenter: RadarE2EGeoJSONPoint(coordinates: [-73.97536, 40.75770]),
            geometryRadius: 100, dwellThreshold: nil, stopDetection: true)

        XCTAssertEqual(Self.dwellSpec.mismatch(with: server), "Staging fixtures missing: dwell-stop dwellThreshold was missing, not 0.25.")
    }

    func testGeofenceSpecTreatsMissingStopDetectionAsFalse() {
        XCTAssertNil(Self.plainSpec.mismatch(with: serverGeofence(stopDetection: nil)))
    }

    func testGeofenceSpecNamesRadiusWhenItDiffers() {
        XCTAssertEqual(Self.plainSpec.mismatch(with: serverGeofence(radius: 120)), "Staging fixtures missing: entry-exit geometryRadius was 120.0, not 100.0.")
    }

    func testGeofenceSpecNamesCenterWhenMoreThanOneMetreOff() throws {
        // 0.00002 degrees of latitude is about 2.2 m.
        let text = try XCTUnwrap(Self.plainSpec.mismatch(with: serverGeofence(latitude: 40.77213)))

        XCTAssertTrue(text.hasPrefix("Staging fixtures missing: entry-exit geometryCenter was "), text)
    }

    func testGeofenceSpecAcceptsCenterWithinOneMetre() {
        // 0.000005 degrees of latitude is about 0.55 m.
        XCTAssertNil(Self.plainSpec.mismatch(with: serverGeofence(latitude: 40.772115)))
    }

    func testGeofenceSpecNamesCenterWhenServerHasNone() {
        let server = RadarE2EServerGeofence(
            enabled: nil, geometryCenter: nil, geometryRadius: 100, dwellThreshold: nil, stopDetection: false)

        XCTAssertEqual(Self.plainSpec.mismatch(with: server), "Staging fixtures missing: entry-exit geometryCenter was missing.")
    }

    func testFixtureMismatchNamesGeofenceWhenServerHasNone() throws {
        StubURLProtocol.answer(with: .response(statusCode: 404, body: "{}"))

        let text = try makeServer().fixtureMismatch(Self.plainSpec, tag: "e2e-movement")

        XCTAssertEqual(text, "Staging fixtures missing: entry-exit was not found.")
    }

    func testFixtureMismatchNamesFieldWhenServerGeofenceDiffers() throws {
        // The stubbed geofence has the dwell spec's threshold and stop detection.
        let text = try makeServer().fixtureMismatch(Self.plainSpec, tag: "e2e-movement")

        XCTAssertEqual(text, "Staging fixtures missing: entry-exit dwellThreshold was 0.25, not missing.")
    }

    /// A server geofence at the plain spec, with `extra` JSON fields after the radius.
    private func plainGeofenceBody(extra: String = "") -> String {
        #"{"meta":{"code":200},"geofence":{"externalId":"entry-exit","tag":"e2e-movement","geometryCenter":{"type":"Point","coordinates":[-73.97536,40.77211]},"geometryRadius":100\#(extra)}}"#
    }

    func testFixtureMismatchNamesGeofenceWhenServerHasItDisabled() throws {
        StubURLProtocol.answer(with: .response(statusCode: 200, body: plainGeofenceBody(extra: #","enabled":false"#)))

        let text = try makeServer().fixtureMismatch(Self.plainSpec, tag: "e2e-movement")

        XCTAssertEqual(text, "Staging fixtures missing: entry-exit is disabled.")
    }

    func testFixtureMismatchIsNilWhenServerGeofenceHasNoEnabledField() throws {
        StubURLProtocol.answer(with: .response(statusCode: 200, body: plainGeofenceBody()))

        XCTAssertNil(try makeServer().fixtureMismatch(Self.plainSpec, tag: "e2e-movement"))
    }

    func testFixtureMismatchThrowsWhenKeyRejected() {
        StubURLProtocol.answer(with: .response(statusCode: 401, body: "{}"))

        XCTAssertThrowsError(try makeServer().fixtureMismatch(Self.plainSpec, tag: "e2e-movement")) {
            XCTAssertEqual($0 as? RadarE2EServerError, .keyRejected(route: Self.geofenceRoute, statusCode: 401))
        }
    }

    func testServerUserMatchesWhenIdLocationAndTaggedGeofencesAgree() {
        XCTAssertNil(mismatch(of: serverUser(geofences: [(tag: "e2e-movement", externalId: "overlap-a")]), geofences: ["overlap-a"]))
    }

    func testServerUserNamesUserIdWhenItDiffers() {
        XCTAssertEqual(mismatch(of: serverUser(userId: "ios-e2e-2")), "user.userId was not this run's user ID.")
    }

    func testServerUserNamesLocationWhenFartherThanTolerance() {
        // 0.001 degrees of latitude is about 111 m.
        XCTAssertEqual(mismatch(of: serverUser(latitude: 40.78482)), "user.location was 111 m from the expected location, not within 100 m.")
    }

    func testServerUserNamesLocationWhenMissing() {
        XCTAssertEqual(mismatch(of: serverUser(latitude: nil)), "user.location was missing.")
    }

    func testServerUserMatchesWhenStoppedAgrees() {
        XCTAssertNil(mismatch(of: serverUser(stopped: true), stopped: true))
        XCTAssertNil(mismatch(of: serverUser(stopped: false), stopped: false))
    }

    func testServerUserNamesStoppedWhenItDiffers() {
        XCTAssertEqual(mismatch(of: serverUser(stopped: false), stopped: true), "user.stopped was false, not true.")
    }

    func testServerUserNamesStoppedWhenServerHasNone() {
        XCTAssertEqual(mismatch(of: serverUser(stopped: nil), stopped: true), "user.stopped was missing, not true.")
    }

    func testServerUserSkipsStoppedWhenNotExpected() {
        XCTAssertNil(mismatch(of: serverUser(stopped: true)))
        XCTAssertNil(mismatch(of: serverUser(stopped: false)))
        XCTAssertNil(mismatch(of: serverUser(stopped: nil)))
    }

    func testServerUserNamesUpdatedAtWhenOlderThanTheTrackItMustHaveSeen() {
        let cases: [(condition: String, updatedAt: String?, text: String)] = [
            ("a millisecond older", "2026-01-02T03:04:05.677Z", "user.updatedAt was 1 ms before the track the test waited on."),
            ("missing", nil, "user.updatedAt was missing or not a timestamp."),
            ("not a timestamp", "yesterday", "user.updatedAt was missing or not a timestamp."),
        ]
        for (condition, updatedAt, text) in cases {
            XCTAssertEqual(serverUser(updatedAt: updatedAt).staleness(notBeforeMs: 1_767_323_045_678), text, condition)
        }
    }

    func testServerUserAcceptsUpdatedAtAtOrAfterTheTrackItMustHaveSeen() {
        for updatedAt in ["2026-01-02T03:04:05.678Z", "2026-01-02T03:04:05.679Z"] {
            XCTAssertNil(serverUser(updatedAt: updatedAt).staleness(notBeforeMs: 1_767_323_045_678), updatedAt)
        }
    }

    func testServerUserNamesGeofencesWhenTaggedSetDiffers() {
        let user = serverUser(geofences: [(tag: "e2e-movement", externalId: "overlap-a")])

        XCTAssertEqual(
            mismatch(of: user, geofences: ["overlap-a", "overlap-b"]),
            #"user.geofences with tag e2e-movement were ["overlap-a"], not ["overlap-a", "overlap-b"]."#)
    }

    func testServerUserIgnoresGeofencesWithOtherTags() {
        XCTAssertNil(mismatch(of: serverUser(geofences: [(tag: "elsewhere", externalId: "stray")])))
    }
}
