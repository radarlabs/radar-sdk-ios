//
//  RadarBeacon.swift
//  RadarSDK
//
//  Created by Alan Charles on 3/19/26.
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import Foundation

struct RadarBeaconSwift: Codable, Sendable {
    let id: String
    let description: String?
    let tag: String?
    let externalId: String?
    let uuid: String
    let major: String
    let minor: String
    let geometry: RadarCoordinate?

    enum CodingKeys: String, CodingKey {
        case id = "_id"
        case description
        case tag
        case externalId
        case uuid
        case major
        case minor
        case geometry
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(String.self, forKey: .id) ?? ""
        description = try container.decodeIfPresent(String.self, forKey: .description)
        tag = try container.decodeIfPresent(String.self, forKey: .tag)
        externalId = try container.decodeIfPresent(String.self, forKey: .externalId)
        uuid = try container.decode(String.self, forKey: .uuid)
        major = try container.decode(String.self, forKey: .major)
        minor = try container.decode(String.self, forKey: .minor)

        if let geoJSON = try container.decodeIfPresent(GeoJSONPoint.self, forKey: .geometry) {
            geometry = RadarCoordinate(latitude: geoJSON.coordinates[1], longitude: geoJSON.coordinates[0])
        } else {
            geometry = nil
        }
    }

    init(
        id: String, description: String?, tag: String?, externalId: String?,
        uuid: String, major: String, minor: String, geometry: RadarCoordinate?
    ) {
        self.id = id
        self.description = description
        self.tag = tag
        self.externalId = externalId
        self.uuid = uuid
        self.major = major
        self.minor = minor
        self.geometry = geometry
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encodeIfPresent(description, forKey: .description)
        try container.encodeIfPresent(tag, forKey: .tag)
        try container.encodeIfPresent(externalId, forKey: .externalId)
        try container.encode(uuid, forKey: .uuid)
        try container.encode(major, forKey: .major)
        try container.encode(minor, forKey: .minor)
        if let geometry = geometry {
            try container.encode(
                GeoJSONPoint(coordinates: [geometry.longitude, geometry.latitude]),
                forKey: .geometry
            )
        }
    }
}

private struct GeoJSONPoint: Codable, Sendable {
    let coordinates: [Double]
}

/// Represents a Bluetooth beacon.
///
/// - SeeAlso: https://radar.com/documentation/beacons
@objc(RadarBeacon)
@objcMembers
public final class RadarBeacon: NSObject, @unchecked Sendable {
    /// The Radar ID of the beacon.
    public let _id: String?  // swiftlint:disable:this identifier_name
    /// The description of the beacon. Not to be confused with the `NSObject` `description` property.
    public let __description: String?  // swiftlint:disable:this identifier_name
    /// The tag of the beacon.
    public let tag: String?
    /// The external ID of the beacon.
    public let externalId: String?

    // Partial regions can omit IDs. Keep them absent in the payload even though the public strings are nonoptional.
    private let rawUUID: String?
    private let rawMajor: String?
    private let rawMinor: String?

    /// The UUID of the beacon.
    public var uuid: String { rawUUID ?? "" }
    /// The major ID of the beacon.
    public var major: String { rawMajor ?? "" }
    /// The minor ID of the beacon.
    public var minor: String { rawMinor ?? "" }
    /// The optional set of custom key-value pairs for the beacon.
    public let metadata: [AnyHashable: Any]?
    /// The location of the beacon.
    public let geometry: RadarCoordinate?

    // Ranging can update the signal while another thread reads the beacon.
    private let lock = NSLock()
    private var signal: Int

    /// The RSSI of the beacon, or 0 if not available.
    public var rssi: Int { lock.withLock { signal } }

    func setRssi(_ value: Int) {
        lock.withLock { signal = value }
    }

    public override convenience init() {
        self.init(rawUUID: nil, major: nil, minor: nil)
    }

    @nonobjc private init(
        rawUUID: String?, major: String?, minor: String?, rssi: Int = 0,
        id: String? = nil, description: String? = nil, tag: String? = nil, externalId: String? = nil,
        metadata: [AnyHashable: Any]? = nil, geometry: RadarCoordinate? = nil
    ) {
        self.rawUUID = rawUUID
        rawMajor = major
        rawMinor = minor
        signal = rssi
        _id = id
        __description = description
        self.tag = tag
        self.externalId = externalId
        self.metadata = metadata
        self.geometry = geometry
    }

    public convenience init?(
        id: String, description: String?, tag: String, externalId: String,
        uuid: String, major: String?, minor: String?, metadata: [AnyHashable: Any]?, geometry: RadarCoordinate
    ) {
        self.init(
            rawUUID: uuid, major: major, minor: minor, id: id, description: description,
            tag: tag, externalId: externalId, metadata: metadata, geometry: geometry)
    }

    @objc(initWithUUID:major:minor:rssi:)
    convenience init(uuid: String, major: String, minor: String, rssi: Int) {
        self.init(rawUUID: uuid, major: major, minor: minor, rssi: rssi)
    }

    convenience init?(object: Any) {
        guard let dict = object as? NSDictionary,
            let geometry = RadarCoordinate(modelPoint: dict["geometry"])
        else { return nil }
        self.init(
            rawUUID: dict["uuid"] as? String, major: dict["major"] as? String, minor: dict["minor"] as? String,
            id: dict["_id"] as? String, description: dict["description"] as? String,
            tag: dict["tag"] as? String, externalId: dict["externalId"] as? String,
            metadata: dict["metadata"] as? [AnyHashable: Any], geometry: geometry)
    }

    @objc(beaconsFromObject:)
    static func beacons(from object: Any) -> [RadarBeacon]? {
        guard let items = object as? [Any] else { return nil }
        return items.map(RadarBeacon.init(object:)) as? [RadarBeacon]
    }

    @objc(fromCLBeaconRegion:)
    static func from(_ region: CLBeaconRegion) -> RadarBeacon {
        RadarBeacon(rawUUID: region.uuid.uuidString, major: region.major?.stringValue, minor: region.minor?.stringValue)
    }

    @objc(fromCLBeacon:)
    static func from(_ beacon: CLBeacon) -> RadarBeacon {
        RadarBeacon(uuid: beacon.uuid.uuidString, major: beacon.major.stringValue, minor: beacon.minor.stringValue, rssi: beacon.rssi)
    }

    @objc(arrayForBeacons:)
    public static func array(for beacons: [RadarBeacon]?) -> [[AnyHashable: Any]]? {
        beacons?.map { $0.dictionaryValue() }
    }

    public func dictionaryValue() -> [AnyHashable: Any] {
        var dict: [AnyHashable: Any] = ["type": "ibeacon"]
        dict["_id"] = _id
        dict["description"] = __description
        dict["tag"] = tag
        dict["externalId"] = externalId
        dict["uuid"] = rawUUID?.lowercased()
        dict["major"] = rawMajor
        dict["minor"] = rawMinor
        let strength = rssi
        if strength != 0 { dict["rssi"] = strength }
        if externalId != nil { dict["metadata"] = metadata }
        dict["geometry"] = geometry?.dictionaryValue()
        return dict
    }

    public override func isEqual(_ object: Any?) -> Bool {
        guard let other = object as? RadarBeacon else { return false }
        if self === other { return true }
        guard let rawUUID, let rawMajor, let rawMinor else { return false }
        return rawUUID == other.rawUUID && rawMajor == other.rawMajor && rawMinor == other.rawMinor
    }

    public override var hash: Int {
        ((rawUUID as NSString?)?.hash ?? 0) ^ ((rawMajor as NSString?)?.hash ?? 0) ^ ((rawMinor as NSString?)?.hash ?? 0)
    }
}
