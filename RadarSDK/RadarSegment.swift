//
//  RadarSegment.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation

struct RadarSegmentSwift: Codable, Sendable, Equatable {
    let description: String
    let externalId: String
}

/// Represents a user segment.
@objc(RadarSegment)
@objcMembers
public final class RadarSegment: NSObject {
    /// The description of the segment.
    public let __description: String  // swiftlint:disable:this identifier_name
    /// The external ID of the segment.
    public let externalId: String

    public override convenience init() {
        self.init(description: "", externalId: "")
    }

    init(description: String, externalId: String) {
        __description = description
        self.externalId = externalId
    }

    convenience init?(object: Any?) {
        guard let dict = object as? NSDictionary,
            let description = dict["description"] as? String,
            let externalId = dict["externalId"] as? String
        else { return nil }
        self.init(description: description, externalId: externalId)
    }

    @objc(arrayForSegments:)
    public static func array(for segments: [RadarSegment]?) -> [[AnyHashable: Any]]? {
        segments?.map { $0.dictionaryValue() }
    }

    public func dictionaryValue() -> [AnyHashable: Any] {
        ["description": __description, "externalId": externalId]
    }
}
