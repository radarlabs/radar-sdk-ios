import XCTest

/// The checks a journey makes on the trip `RadarE2EServer` returns.
final class RadarE2EServerTripTests: XCTestCase {
    /// A completed leg to `externalId` that arrived and completed at those seconds past the minute.
    private func leg(_ externalId: String, status: String = "completed", arrived: Int? = 1, completed: Int? = 2) -> RadarE2EServerTripLeg {
        func time(_ second: Int?) -> String? { second.map { "2026-01-02T03:04:0\($0).000Z" } }
        return RadarE2EServerTripLeg(
            status: status, destination: .init(source: .init(data: .init(externalId: externalId))), arrivedAt: time(arrived), completedAt: time(completed))
    }

    private func trip(status: String = "completed", destination: String? = nil, legs: [RadarE2EServerTripLeg]? = nil) -> RadarE2EServerTrip {
        RadarE2EServerTrip(userId: "ios-e2e-1", status: status, destinationGeofenceExternalId: destination, legs: legs)
    }

    func testTripMatchesWhenUserStatusAndDestinationAgree() {
        XCTAssertNil(trip(destination: "entry-exit").mismatch(userId: "ios-e2e-1", status: "completed", destination: "entry-exit"))
    }

    func testTripNamesTheFieldThatDiffers() {
        let trip = trip(status: "arrived", destination: "entry-exit")
        XCTAssertEqual(trip.mismatch(userId: "ios-e2e-2", status: "arrived", destination: "entry-exit"), "trip.userId was not this run's user ID.")
        XCTAssertEqual(trip.mismatch(userId: "ios-e2e-1", status: "completed", destination: "entry-exit"), "trip.status was arrived, not completed.")
        XCTAssertEqual(
            trip.mismatch(userId: "ios-e2e-1", status: "arrived", destination: "overlap-a"), "trip.destinationGeofenceExternalId was entry-exit, not overlap-a.")
    }

    func testLegsMatchWhenEachCompletedBeforeTheNextArrived() {
        let trip = trip(legs: [leg("entry-exit", arrived: 1, completed: 2), leg("overlap-a", arrived: 3, completed: 4)])
        XCTAssertNil(trip.legsMismatch(completedInOrder: ["entry-exit", "overlap-a"]))
    }

    func testLegsNameWhatIsWrong() {
        let first = leg("entry-exit", arrived: 1, completed: 3)
        let cases: [(legs: [RadarE2EServerTripLeg]?, name: String)] = [
            (nil, "no legs"),
            ([leg("overlap-a", arrived: 1, completed: 2), leg("entry-exit", arrived: 3, completed: 4)], "another order"),
            ([first, leg("overlap-a", status: "arrived", arrived: 4, completed: 5)], "a leg not completed"),
            ([first, leg("overlap-a", arrived: nil, completed: 5)], "a leg that never arrived"),
            ([first, leg("overlap-a", arrived: 2, completed: 5)], "a leg that arrived before the one ahead of it completed"),
        ]
        for (legs, name) in cases {
            XCTAssertNotNil(trip(legs: legs).legsMismatch(completedInOrder: ["entry-exit", "overlap-a"]), name)
        }
    }
}
