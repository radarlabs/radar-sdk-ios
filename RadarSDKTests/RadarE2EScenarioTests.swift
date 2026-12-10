import CoreLocation
import XCTest

final class RadarE2EScenarioTests: XCTestCase {
    /// The server's nearby search radius, in metres: its dconfig `UPSERT_NEARBY_GEOFENCES_RADIUS`. It keeps the geofences whose geometry intersects that circle around the fix.
    private static let nearbySearchRadius: CLLocationDistance = 1_000
    /// How far from the search radius a geofence's edge must be, so the server's S2 cells clipping the circle can't flip it.
    private static let nearbySearchMargin: CLLocationDistance = 100

    private static func region(_ identifier: String, at location: CLLocation?) -> RadarE2EResult.Region {
        RadarE2EResult.Region(
            identifier: identifier, latitude: location?.coordinate.latitude, longitude: location?.coordinate.longitude, radius: location == nil ? nil : 100)
    }

    private static func result(commands: [RadarE2EResult.CommandAck]?) -> RadarE2EResult {
        var result = RadarE2EResult.waiting
        result.commands = commands
        return result
    }

    func testCommandUrlPinsTheWireFormatForEachPreset() {
        XCTAssertEqual(RadarE2ECommand.setPreset(.responsive).url.absoluteString, "radare2e://setPreset?preset=responsive")
        XCTAssertEqual(RadarE2ECommand.setPreset(.continuous).url.absoluteString, "radare2e://setPreset?preset=continuous")
    }

    func testCommandParsesItsOwnUrl() {
        for command in [RadarE2ECommand.setPreset(.responsive), .setPreset(.continuous)] {
            XCTAssertEqual(RadarE2ECommand(url: command.url), command)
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
        let commands = [RadarE2EResult.CommandAck(command: .setPreset(.responsive), trackRequestCount: 3)]
        let decoded = try JSONDecoder().decode(RadarE2EResult.self, from: JSONEncoder().encode(Self.result(commands: commands)))
        XCTAssertEqual(decoded.commands, commands)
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
}
