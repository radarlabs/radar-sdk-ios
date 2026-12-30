import CoreLocation
import XCTest

final class RadarE2EScenarioTests: XCTestCase {
    /// The server's nearby search radius, in metres: its dconfig `UPSERT_NEARBY_GEOFENCES_RADIUS`. It keeps the geofences whose geometry intersects that circle around the fix.
    private static let nearbySearchRadius: CLLocationDistance = 1_000
    /// How far from the search radius a geofence's edge must be, so the server's S2 cells clipping the circle can't flip it.
    private static let nearbySearchMargin: CLLocationDistance = 100

    private static func region(_ identifier: String, at location: CLLocation?, radius: Double? = 100) -> RadarE2EResult.Region {
        RadarE2EResult.Region(identifier: identifier, latitude: location?.coordinate.latitude, longitude: location?.coordinate.longitude, radius: radius)
    }

    private static func track(source: String, userUpdatedAtMs: Int?, requestStopped: Bool? = nil, statusCode: Int? = 200) -> RadarE2EResult.Track {
        RadarE2EResult.Track(
            userIdMatches: true, foreground: true, source: source, latitude: nil, longitude: nil, accuracy: nil, updatedAtMsDiff: nil,
            requestStopped: requestStopped, statusCode: statusCode, events: nil, stopped: nil, userUpdatedAtMs: userUpdatedAtMs, geofences: nil, tripExternalId: nil)
    }

    private static func timerTrack(atMs userUpdatedAtMs: Int?) -> RadarE2EResult.Track {
        track(source: "BACKGROUND_LOCATION", userUpdatedAtMs: userUpdatedAtMs)
    }

    private static func result(commands: [RadarE2EResult.CommandAck]?) -> RadarE2EResult {
        var result = RadarE2EResult.waiting
        result.commands = commands
        return result
    }

    private static func result(tracks: [RadarE2EResult.Track]) -> RadarE2EResult {
        var result = RadarE2EResult.waiting
        result.tracks = tracks
        return result
    }

    func testCommandUrlPinsTheWireFormatForEachPreset() {
        XCTAssertEqual(RadarE2ECommand.setPreset(.responsive).url.absoluteString, "radare2e://setPreset?preset=responsive")
        XCTAssertEqual(RadarE2ECommand.setPreset(.continuous).url.absoluteString, "radare2e://setPreset?preset=continuous")
    }

    func testStartTripUrlCarriesItsDestinationsAsJson() {
        XCTAssertEqual(
            RadarE2ECommand.startTrip(destinations: ["entry-exit", "overlap-a"]).url.absoluteString,
            "radare2e://startTrip?destinations=%5B%22entry-exit%22,%22overlap-a%22%5D")
    }

    func testCommandParsesItsOwnUrl() {
        let commands: [RadarE2ECommand] = [
            .setPreset(.responsive), .setPreset(.continuous), .startTrip(destinations: ["entry-exit"]), .startTrip(destinations: ["overlap-a", "entry-exit"]),
            .completeTripLeg, .completeTrip, .cancelTrip,
        ]
        for command in commands {
            XCTAssertEqual(RadarE2ECommand(url: command.url), command)
        }
    }

    func testCommandIsNilForAStartTripWithoutDestinations() throws {
        for query in ["", "?destinations=", "?destinations=%5B%5D", "?destinations=entry-exit", "?destinations=%7B%7D"] {
            let url = try XCTUnwrap(URL(string: "radare2e://startTrip\(query)"))
            XCTAssertNil(RadarE2ECommand(url: url), query)
        }
    }

    func testCommandIgnoresOtherQueryItems() throws {
        let url = try XCTUnwrap(URL(string: "radare2e://setPreset?other=1&preset=responsive&more=2"))
        XCTAssertEqual(RadarE2ECommand(url: url), .setPreset(.responsive))
    }

    func testCommandIsNilForAnotherScheme() throws {
        let url = try XCTUnwrap(URL(string: "https://setPreset?preset=continuous"))
        XCTAssertNil(RadarE2ECommand(url: url))
    }

    func testCommandIsNilForAnUnknownName() throws {
        let url = try XCTUnwrap(URL(string: "radare2e://setTrip?preset=continuous"))
        XCTAssertNil(RadarE2ECommand(url: url))
    }

    func testCommandIsNilWithoutAPreset() throws {
        let url = try XCTUnwrap(URL(string: "radare2e://setPreset"))
        XCTAssertNil(RadarE2ECommand(url: url))
    }

    func testCommandIsNilForAnUnknownPreset() throws {
        let url = try XCTUnwrap(URL(string: "radare2e://setPreset?preset=efficient"))
        XCTAssertNil(RadarE2ECommand(url: url))
    }

    func testAckIsNilUntilTheHostPublishesOne() {
        XCTAssertNil(Self.result(commands: nil).ack(of: .setPreset(.responsive), after: 0))
        XCTAssertNil(Self.result(commands: []).ack(of: .setPreset(.responsive), after: 0))
        let acked = Self.result(commands: [.init(command: .setPreset(.responsive), trackRequestCount: 1)])
        XCTAssertNil(acked.ack(of: .setPreset(.responsive), after: 1))
    }

    func testAckAnswersTheCommandSentAfterCount() {
        let first = RadarE2EResult.CommandAck(command: .setPreset(.responsive), trackRequestCount: 1)
        let second = RadarE2EResult.CommandAck(command: .setPreset(.continuous), trackRequestCount: 4)
        let result = Self.result(commands: [first, second])
        XCTAssertEqual(result.ack(of: .setPreset(.responsive), after: 0), first)
        XCTAssertEqual(result.ack(of: .setPreset(.continuous), after: 1), second)
    }

    func testAckIgnoresAnEarlierAckOfTheSameCommand() {
        let earlier = RadarE2EResult.CommandAck(command: .setPreset(.responsive), trackRequestCount: 1)
        let result = Self.result(commands: [earlier])
        XCTAssertNil(result.ack(of: .setPreset(.responsive), after: 1))
    }

    func testAckIsNilWhenTheNextAckIsForAnotherCommand() {
        let result = Self.result(commands: [.init(command: .setPreset(.continuous), trackRequestCount: 1)])
        XCTAssertNil(result.ack(of: .setPreset(.responsive), after: 0))
    }

    func testResultCommandsSurviveTheJsonRoundTrip() throws {
        let commands = [RadarE2EResult.CommandAck(command: .setPreset(.responsive), trackRequestCount: 3, elapsed: 12.5)]
        let decoded = try JSONDecoder().decode(RadarE2EResult.self, from: JSONEncoder().encode(Self.result(commands: commands)))
        XCTAssertEqual(decoded.commands, commands)
        XCTAssertEqual(decoded.commands?.first?.elapsed, 12.5)
    }

    func testAckWithoutElapsedDecodesToNil() throws {
        let json = Data(#"{"command":{"setPreset":{"_0":"responsive"}},"trackRequestCount":3}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(RadarE2EResult.CommandAck.self, from: json).elapsed)
    }

    func testResultWithoutCommandsDecodesToNil() throws {
        let json = Data(#"{"status":"SUCCESS","userIdMatches":true,"trackRequestCount":0}"#.utf8)
        XCTAssertNil(try JSONDecoder().decode(RadarE2EResult.self, from: json).commands)
    }

    func testSpecIsMonitoredBySyncedRegionAtItsCentre() {
        let spec = RadarE2EConfiguration.entryExit
        XCTAssertTrue(spec.isMonitored(in: [Self.region("radar_geofence_abc123", at: spec.center)]))
    }

    func testSpecIsNotMonitoredByBubbleAtItsCentre() {
        let spec = RadarE2EConfiguration.entryExit
        XCTAssertFalse(spec.isMonitored(in: [Self.region("radar_bubble_abc123", at: spec.center)]))
    }

    func testSpecIsNotMonitoredByRegionTwoMetresOff() {
        let spec = RadarE2EConfiguration.entryExit
        XCTAssertFalse(spec.isMonitored(in: [Self.region("radar_geofence_abc123", at: spec.center.south(by: 2))]))
    }

    func testSpecIsNotMonitoredByRegionWithoutCentre() {
        let spec = RadarE2EConfiguration.entryExit
        XCTAssertFalse(spec.isMonitored(in: [Self.region("radar_geofence_abc123", at: nil)]))
    }

    func testSpecIsMonitoredByRegionAtItsCentreWithAnotherRadius() {
        let spec = RadarE2EConfiguration.entryExit
        XCTAssertTrue(spec.isMonitored(in: [Self.region("radar_geofence_abc123", at: spec.center, radius: 150)]))
    }

    func testSpecIsMonitoredByRegionAtItsCentreWithoutRadius() {
        let spec = RadarE2EConfiguration.entryExit
        XCTAssertTrue(spec.isMonitored(in: [Self.region("radar_geofence_abc123", at: spec.center, radius: nil)]))
    }

    func testSpecReportsRegionAtItsCentreWithAnotherRadius() {
        let spec = RadarE2EConfiguration.entryExit
        let regions = [Self.region("radar_geofence_abc123", at: spec.center, radius: 150)]
        XCTAssertEqual(spec.regionsWithWrongRadius(in: regions).map(\.identifier), ["radar_geofence_abc123"])
    }

    func testSpecReportsRegionAtItsCentreWithoutRadius() {
        let spec = RadarE2EConfiguration.entryExit
        let regions = [Self.region("radar_geofence_abc123", at: spec.center, radius: nil)]
        XCTAssertEqual(spec.regionsWithWrongRadius(in: regions).map(\.identifier), ["radar_geofence_abc123"])
    }

    func testSpecReportsNoRegionAtItsCentreWithItsRadius() {
        let spec = RadarE2EConfiguration.entryExit
        XCTAssertEqual(spec.regionsWithWrongRadius(in: [Self.region("radar_geofence_abc123", at: spec.center, radius: 100)]).map(\.identifier), [])
    }

    func testSpecReportsNoRegionCentredElsewhere() {
        let spec = RadarE2EConfiguration.entryExit
        let regions = [Self.region("radar_geofence_abc123", at: spec.center.south(by: 500), radius: 150)]
        XCTAssertEqual(spec.regionsWithWrongRadius(in: regions).map(\.identifier), [])
    }

    func testNearbySyncStopsSyncExactlyTheGeofencesWithinOneKilometreOfTheirEdges() {
        let geofences = RadarE2EConfiguration.movementGeofences
        for (index, stop) in RadarE2EConfiguration.nearbySyncStops.enumerated() {
            XCTAssertTrue(stop.synced.isSubset(of: Set(geofences.map(\.externalId))), "Stop \(index) names a geofence that isn't a movement geofence.")
            for spec in geofences {
                let edgeDistance = max(0, stop.location.distance(from: spec.center) - spec.radius)
                if stop.synced.contains(spec.externalId) {
                    XCTAssertLessThanOrEqual(edgeDistance, Self.nearbySearchRadius - Self.nearbySearchMargin, "Stop \(index) is too near the edge of \(spec.externalId) to be sure it syncs.")
                } else {
                    XCTAssertGreaterThanOrEqual(edgeDistance, Self.nearbySearchRadius + Self.nearbySearchMargin, "Stop \(index) is too near the edge of \(spec.externalId) to be sure it doesn't sync.")
                }
            }
        }
    }

    func testTimerTracksTenSecondsApartAreNotTooClose() {
        let tracks = [Self.timerTrack(atMs: 1_000_000), Self.timerTrack(atMs: 1_010_000), Self.timerTrack(atMs: 1_020_000)]
        XCTAssertEqual(tracks.timerTracksTooClose(minimumGap: 5), [])
    }

    func testTimerTrackThreeSecondsAfterThePreviousIsTooClose() {
        let tracks = [Self.timerTrack(atMs: 1_000_000), Self.timerTrack(atMs: 1_003_000), Self.timerTrack(atMs: 1_013_000)]
        XCTAssertEqual(tracks.timerTracksTooClose(minimumGap: 5), [1])
    }

    func testTimerTrackExactlyTheMinimumGapAfterThePreviousIsNotTooClose() {
        let tracks = [Self.timerTrack(atMs: 1_000_000), Self.timerTrack(atMs: 1_005_000)]
        XCTAssertEqual(tracks.timerTracksTooClose(minimumGap: 5), [])
    }

    func testRegionTracksBetweenTimerTracksAreIgnored() {
        let tracks = [Self.timerTrack(atMs: 1_000_000), Self.track(source: "GEOFENCE_ENTER", userUpdatedAtMs: 1_001_000), Self.timerTrack(atMs: 1_010_000)]
        XCTAssertEqual(tracks.timerTracksTooClose(minimumGap: 5), [])
    }

    func testTimerTrackWithoutUpdatedAtIsListed() {
        let tracks = [Self.timerTrack(atMs: 1_000_000), Self.timerTrack(atMs: nil), Self.timerTrack(atMs: 1_010_000)]
        XCTAssertEqual(tracks.timerTracksTooClose(minimumGap: 5), [1])
    }

    func testTimerTracksSkipRegionTracksAndTracksLoggedBeforeTheRequestCount() {
        let result = Self.result(tracks: [
            Self.track(source: "BACKGROUND_LOCATION", userUpdatedAtMs: 1_000),
            Self.track(source: "BACKGROUND_LOCATION", userUpdatedAtMs: 2_000, requestStopped: true),
            Self.track(source: "GEOFENCE_EXIT", userUpdatedAtMs: 3_000),
            Self.track(source: "BACKGROUND_LOCATION", userUpdatedAtMs: 4_000, statusCode: nil),
        ])
        XCTAssertEqual(result.timerTracks(after: 1).map(\.userUpdatedAtMs), [2_000, 4_000])
    }

    func testMovingTimerTracksSkipTracksLoggedBeforeTheRequestCount() {
        let result = Self.result(tracks: [
            Self.track(source: "BACKGROUND_LOCATION", userUpdatedAtMs: 1_000, requestStopped: false),
            Self.track(source: "BACKGROUND_LOCATION", userUpdatedAtMs: 2_000, requestStopped: false),
            Self.track(source: "BACKGROUND_LOCATION", userUpdatedAtMs: 3_000, requestStopped: false),
        ])
        XCTAssertEqual(result.movingTimerTracks(after: 1).map(\.userUpdatedAtMs), [2_000, 3_000])
    }

    func testMovingTimerTracksIgnoreRegionStoppedAndUnansweredTracks() {
        let result = Self.result(tracks: [
            Self.track(source: "GEOFENCE_ENTER", userUpdatedAtMs: 1_000, requestStopped: false),
            Self.track(source: "BACKGROUND_LOCATION", userUpdatedAtMs: 2_000, requestStopped: true),
            Self.track(source: "BACKGROUND_LOCATION", userUpdatedAtMs: 3_000, requestStopped: false, statusCode: nil),
            Self.track(source: "BACKGROUND_LOCATION", userUpdatedAtMs: 4_000, requestStopped: nil),
            Self.track(source: "BACKGROUND_LOCATION", userUpdatedAtMs: 5_000, requestStopped: false),
        ])
        XCTAssertEqual(result.movingTimerTracks(after: 0).map(\.userUpdatedAtMs), [5_000])
    }
}
