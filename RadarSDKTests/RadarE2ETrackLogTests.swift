import XCTest

final class RadarE2ETrackLogTests: XCTestCase {
    private static let host = "https://api.example.com"
    private static let foregroundUser = """
        {"userId":"ios-e2e-1","foreground":true,"source":"FOREGROUND_LOCATION","location":{"type":"Point","coordinates":[-73.97536,40.78382]}}
        """

    /// The Swift location manager logs with a leading eagle; the Objective-C one logs the bare message.
    private static let locationLogPrefixes = ["🦅 ", ""]
    private static let backgroundSuffix = " | backgroundTimeRemaining = 29.5"

    private func requestLine(_ path: String, method: String = "POST", host: String = host, params: String = "{}") -> String {
        "📍 Radar API request | method = \(method); url = \(host)\(path); headers = {\"Authorization\":\"test-header-value\"}; params = \(params) | backgroundTimeRemaining = 29.5"
    }

    private func responseLine(_ path: String, statusCode: Int = 200, res: String = "{}") -> String {
        "📍 Radar API response | method = POST; url = \(Self.host)\(path); statusCode = \(statusCode); latency = 0.25; res = \(res) | backgroundTimeRemaining = 29.5"
    }

    private func makeLog() -> RadarE2ETrackLog {
        RadarE2ETrackLog(host: Self.host)
    }

    func testRecordKeepsTrackRequestToConfiguredHost() {
        var log = makeLog()
        log.record(requestLine("/v1/track"))
        XCTAssertEqual(log.exchanges.count, 1)
    }

    func testRecordKeepsReplayRequestAsTrackRequest() {
        var log = makeLog()
        log.record(requestLine("/v1/track/replay"))
        XCTAssertEqual(log.exchanges.count, 1)
    }

    func testRecordIgnoresRequestsToOtherPaths() {
        var log = makeLog()
        log.record(requestLine("/v1/config", method: "GET"))
        log.record(requestLine("/v1/track-other"))
        XCTAssertEqual(log.exchanges.count, 0)
    }

    func testRecordIgnoresTrackRequestsToOtherHosts() {
        var log = makeLog()
        log.record(requestLine("/v1/track", host: "https://other.example.com"))
        XCTAssertEqual(log.exchanges.count, 0)
    }

    func testRecordDecodesRequestParams() {
        var log = makeLog()
        log.record(
            requestLine(
                "/v1/track",
                params: #"{"userId":"ios-e2e-1","foreground":true,"source":"FOREGROUND_LOCATION","latitude":40.78382,"longitude":-73.97536}"#))
        let request = log.exchanges.first?.request
        XCTAssertEqual(request?.userId, "ios-e2e-1")
        XCTAssertEqual(request?.foreground, true)
        XCTAssertEqual(request?.source, "FOREGROUND_LOCATION")
        XCTAssertEqual(request?.latitude, 40.78382)
        XCTAssertEqual(request?.longitude, -73.97536)
    }

    func testRecordDecodesRequestAccuracyAndAge() {
        var log = makeLog()
        log.record(requestLine("/v1/track", params: #"{"accuracy":1414.5,"updatedAtMsDiff":195000}"#))
        XCTAssertEqual(log.exchanges.first?.request?.accuracy, 1414.5)
        XCTAssertEqual(log.exchanges.first?.request?.updatedAtMsDiff, 195000)
    }

    func testRecordLeavesAccuracyAndAgeEmptyWhenParamsHaveNone() {
        var log = makeLog()
        log.record(requestLine("/v1/track"))
        XCTAssertNotNil(log.exchanges.first?.request)
        XCTAssertNil(log.exchanges.first?.request?.accuracy)
        XCTAssertNil(log.exchanges.first?.request?.updatedAtMsDiff)
    }

    func testRecordDecodesRequestStoppedAndLeavesItEmptyWhenParamsHaveNone() {
        var log = makeLog()
        log.record(requestLine("/v1/track", params: #"{"userId":"ios-e2e-1","stopped":true}"#))
        log.record(requestLine("/v1/track", params: #"{"userId":"ios-e2e-1","stopped":false}"#))
        log.record(requestLine("/v1/track", params: #"{"userId":"ios-e2e-1"}"#))
        XCTAssertEqual(log.exchanges.map { $0.request?.stopped }, [true, false, nil])
    }

    func testRecordPairsResponseWithItsRequest() {
        var log = makeLog()
        log.record(requestLine("/v1/track"))
        log.record(responseLine("/v1/track", res: #"{"meta":{"code":200},"user":\#(Self.foregroundUser)}"#))
        let exchange = log.exchanges.first
        XCTAssertEqual(exchange?.statusCode, 200)
        XCTAssertEqual(exchange?.response?.meta?.code, 200)
        XCTAssertEqual(exchange?.response?.user?.userId, "ios-e2e-1")
        XCTAssertEqual(exchange?.response?.user?.foreground, true)
        XCTAssertEqual(exchange?.response?.user?.source, "FOREGROUND_LOCATION")
        XCTAssertEqual(exchange?.response?.user?.location?.coordinates, [-73.97536, 40.78382])
    }

    func testRecordLeavesMetaCodeEmptyWhenResponseHasNone() {
        var log = makeLog()
        log.record(requestLine("/v1/track"))
        log.record(responseLine("/v1/track", res: #"{"user":\#(Self.foregroundUser)}"#))
        XCTAssertNil(log.exchanges.first?.response?.meta?.code)
        XCTAssertEqual(log.exchanges.first?.response?.user?.userId, "ios-e2e-1")
    }

    func testRecordDecodesResponseEventTypesWithGeofenceExternalIds() {
        var log = makeLog()
        log.record(requestLine("/v1/track"))
        log.record(
            responseLine(
                "/v1/track",
                res:
                    #"{"user":\#(Self.foregroundUser),"events":[{"type":"user.entered_geofence","geofence":{"externalId":"entry-exit","tag":"e2e-movement"}},{"type":"user.exited_geofence","geofence":{"externalId":"overlap-a"}}]}"#
            ))
        let events = log.exchanges.first?.response?.events
        XCTAssertEqual(events?.map(\.type), ["user.entered_geofence", "user.exited_geofence"])
        XCTAssertEqual(events?.map { $0.geofence?.externalId }, ["entry-exit", "overlap-a"])
    }

    func testRecordDecodesTheTripOfATripEvent() {
        var log = makeLog()
        log.record(requestLine("/v1/track"))
        log.record(
            responseLine(
                "/v1/track",
                res: #"{"user":\#(Self.foregroundUser),"events":[{"type":"user.arrived_at_trip_destination","trip":{"externalId":"trip-1","status":"arrived"}}]}"#))
        XCTAssertEqual(log.exchanges.first?.response?.events?.map { $0.trip?.externalId }, ["trip-1"])
    }

    func testRecordDecodesTheTripOfTheResponseUser() {
        var log = makeLog()
        log.record(requestLine("/v1/track"))
        log.record(responseLine("/v1/track", res: #"{"user":{"userId":"ios-e2e-1","trip":{"externalId":"trip-1","status":"started"}}}"#))
        XCTAssertEqual(log.exchanges.first?.response?.user?.trip?.externalId, "trip-1")
    }

    func testRecordKeepsEventTypeWhenEventHasNoGeofence() {
        var log = makeLog()
        log.record(requestLine("/v1/track"))
        log.record(
            responseLine("/v1/track", res: #"{"user":\#(Self.foregroundUser),"events":[{"type":"user.entered_place","place":{"name":"example"}}]}"#))
        let events = log.exchanges.first?.response?.events
        XCTAssertEqual(events?.map(\.type), ["user.entered_place"])
        XCTAssertEqual(events?.count, 1)
        XCTAssertNil(events?.first?.geofence)
    }

    func testRecordDecodesResponseUserStopped() {
        var log = makeLog()
        log.record(requestLine("/v1/track"))
        log.record(requestLine("/v1/track"))
        log.record(responseLine("/v1/track", res: #"{"user":{"userId":"ios-e2e-1","stopped":true}}"#))
        log.record(responseLine("/v1/track", res: #"{"user":{"userId":"ios-e2e-1","stopped":false}}"#))
        XCTAssertEqual(log.exchanges.map { $0.response?.user?.stopped }, [true, false])
    }

    func testRecordDecodesResponseUserUpdatedAtAsMilliseconds() {
        var log = makeLog()
        log.record(requestLine("/v1/track"))
        log.record(responseLine("/v1/track", res: #"{"user":{"userId":"ios-e2e-1","updatedAt":"2026-01-02T03:04:05.678Z"}}"#))
        XCTAssertEqual(log.exchanges.first?.response?.user?.updatedAtMs, 1_767_323_045_678)
    }

    func testRecordLeavesResponseUserUpdatedAtEmptyWhenMissingOrNotATimestamp() {
        var log = makeLog()
        log.record(requestLine("/v1/track"))
        log.record(requestLine("/v1/track"))
        log.record(responseLine("/v1/track", res: #"{"user":{"userId":"ios-e2e-1"}}"#))
        log.record(responseLine("/v1/track", res: #"{"user":{"userId":"ios-e2e-1","updatedAt":"yesterday"}}"#))
        XCTAssertEqual(log.exchanges.map { $0.response?.user?.userId }, ["ios-e2e-1", "ios-e2e-1"])
        XCTAssertEqual(log.exchanges.map { $0.response?.user?.updatedAtMs }, [nil, nil])
    }

    func testRecordDecodesResponseUserGeofenceExternalIds() {
        var log = makeLog()
        log.record(requestLine("/v1/track"))
        log.record(
            responseLine(
                "/v1/track",
                res: #"{"user":{"userId":"ios-e2e-1","geofences":[{"externalId":"overlap-a","tag":"e2e-movement"},{"externalId":"overlap-b"}]}}"#))
        XCTAssertEqual(log.exchanges.first?.response?.user?.geofences?.map(\.externalId), ["overlap-a", "overlap-b"])
    }

    func testRecordKeepsStatusCodeWhenResponseBodyIsNotAnObject() {
        var log = makeLog()
        log.record(requestLine("/v1/track"))
        log.record(responseLine("/v1/track", statusCode: 500, res: "not json"))
        XCTAssertEqual(log.exchanges.first?.statusCode, 500)
        XCTAssertNil(log.exchanges.first?.response)
    }

    func testRecordIgnoresResponseWithoutRequest() {
        var log = makeLog()
        log.record(responseLine("/v1/track"))
        XCTAssertEqual(log.exchanges.count, 0)
    }

    func testRecordPairsResponseDeliveredBeforeItsRequest() {
        var log = makeLog()
        log.record(responseLine("/v1/track", res: #"{"user":\#(Self.foregroundUser)}"#))
        log.record(requestLine("/v1/track"))
        XCTAssertEqual(log.exchanges.first?.statusCode, 200)
        XCTAssertEqual(log.exchanges.first?.response?.user?.userId, "ios-e2e-1")
    }

    func testExchangesSinceSkipsEarlierExchanges() {
        var log = makeLog()
        log.record(requestLine("/v1/track"))
        log.record(requestLine("/v1/track/replay"))
        XCTAssertEqual(log.exchanges(since: 1).map(\.url), ["\(Self.host)/v1/track/replay"])
    }

    func testRecordKeepsHandledLocationSourceAsLocationEvent() {
        for prefix in Self.locationLogPrefixes {
            var log = makeLog()
            log.record("\(prefix)Handling location | source = FOREGROUND_LOCATION; location = <+40.78382,-73.97536> +/- 5.00m\(Self.backgroundSuffix)")
            XCTAssertEqual(log.locationEvents, ["handled FOREGROUND_LOCATION"], "prefix \"\(prefix)\"")
        }
    }

    func testRecordKeepsHandledLocationSourceWhenNothingFollowsIt() {
        var log = makeLog()
        log.record("Handling location | source = BACKGROUND_LOCATION\(Self.backgroundSuffix)")
        XCTAssertEqual(log.locationEvents, ["handled BACKGROUND_LOCATION"])
    }

    func testRecordKeepsLocationTimeoutAsLocationEvent() {
        for prefix in Self.locationLogPrefixes {
            var log = makeLog()
            log.record("\(prefix)Location timeout\(Self.backgroundSuffix)")
            XCTAssertEqual(log.locationEvents, ["timeout"], "prefix \"\(prefix)\"")
        }
    }

    func testRecordKeepsLocationErrorDomainAndCodeAsLocationEvent() {
        for prefix in Self.locationLogPrefixes {
            var log = makeLog()
            log.record("\(prefix)CLLocation manager error | error = Error Domain=kCLErrorDomain Code=1 \"(null)\"\(Self.backgroundSuffix)")
            XCTAssertEqual(log.locationEvents, ["error kCLErrorDomain 1"], "prefix \"\(prefix)\"")
        }
    }

    func testRecordKeepsLocationEventsInLogOrder() {
        var log = makeLog()
        log.record("🦅 Handling location | source = FOREGROUND_LOCATION; location = <+40.78382,-73.97536>\(Self.backgroundSuffix)")
        log.record("🦅 Location timeout\(Self.backgroundSuffix)")
        log.record("CLLocation manager error | error = Error Domain=kCLErrorDomain Code=0 \"(null)\"\(Self.backgroundSuffix)")
        XCTAssertEqual(log.locationEvents, ["handled FOREGROUND_LOCATION", "timeout", "error kCLErrorDomain 0"])
    }

    func testRecordIgnoresUnrelatedLinesForLocationEvents() {
        var log = makeLog()
        log.record("🦅 Starting tracking\(Self.backgroundSuffix)")
        log.record("Location timeout reached later\(Self.backgroundSuffix)")
        log.record(requestLine("/v1/track", params: #"{"source":"Location timeout"}"#))
        XCTAssertEqual(log.locationEvents, [])
    }

    func testRecordReplacesUnexpectedLocationSourceWithOther() {
        var log = makeLog()
        log.record("🦅 Handling location | source = https://api.example.com/v1?key=secret; location = <+40.78382,-73.97536>\(Self.backgroundSuffix)")
        XCTAssertEqual(log.locationEvents, ["handled other"])
    }

    func testRecordReplacesUnexpectedErrorDomainWithOtherAndKeepsCode() {
        var log = makeLog()
        log.record("🦅 CLLocation manager error | error = Error Domain=https://api.example.com/v1?key=secret Code=1 \"(null)\"\(Self.backgroundSuffix)")
        XCTAssertEqual(log.locationEvents, ["error other 1"])
    }

    func testRecordDropsNonNumericErrorCode() {
        var log = makeLog()
        log.record("🦅 CLLocation manager error | error = Error Domain=kCLErrorDomain Code=secret \"(null)\"\(Self.backgroundSuffix)")
        XCTAssertEqual(log.locationEvents, ["error other"])
    }
}

extension RadarE2ETrackLogTests {
    func testRecordCountsTimerStart() {
        for prefix in Self.locationLogPrefixes {
            var log = makeLog()
            log.record("\(prefix)Starting timer | interval = 150; continuousUpdates = false\(Self.backgroundSuffix)")
            XCTAssertEqual(log.timerStartCount, 1, "prefix \"\(prefix)\"")
        }
    }

    func testRecordIgnoresOtherTimerLinesForTimerStartCount() {
        var log = makeLog()
        for line in ["Already started timer", "Stopping timer", "Timer fired"] {
            log.record("🦅 \(line)\(Self.backgroundSuffix)")
        }
        XCTAssertEqual(log.timerStartCount, 0)
    }
}
