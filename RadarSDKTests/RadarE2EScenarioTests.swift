import CoreLocation
import XCTest

final class RadarE2EScenarioTests: XCTestCase {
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
}
