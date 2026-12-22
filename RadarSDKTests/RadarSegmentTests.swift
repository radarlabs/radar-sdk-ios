//
//  RadarSegmentTests.swift
//  RadarSDKTests
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation
import Testing

@testable import RadarSDK

@Suite("RadarSegmentTests")
struct RadarSegmentTests {

    private func parse(_ json: String) throws -> RadarSegment? {
        RadarSegment(object: try JSONSerialization.jsonObject(with: Data(json.utf8)))
    }

    @Test("parses description and externalId, and ignores unknown keys")
    func parsesBothFields() throws {
        let segment = try #require(
            try parse(#"{"description": "Coffee Visitors", "externalId": "coffee-visitors", "unexpected": 1}"#))

        #expect(segment.__description == "Coffee Visitors")
        #expect(segment.externalId == "coffee-visitors")
    }

    @Test(
        "rejects missing and wrongly typed fields",
        arguments: [
            #"{"externalId": "e"}"#,
            #"{"description": "d"}"#,
            #"{"description": 1, "externalId": "e"}"#,
            #"{"description": "d", "externalId": 1}"#,
            "{}",
            "[]",
        ]
    )
    func rejectsInvalidPayloads(json: String) throws {
        #expect(try parse(json) == nil)
    }

    @Test("round-trips through dictionaryValue")
    func roundTrips() throws {
        let dict = RadarSegment(description: "d", externalId: "e").dictionaryValue()
        #expect(dict as? [String: String] == ["description": "d", "externalId": "e"])

        let reparsed = try #require(RadarSegment(object: dict))
        #expect(reparsed.__description == "d")
        #expect(reparsed.externalId == "e")
    }
}
