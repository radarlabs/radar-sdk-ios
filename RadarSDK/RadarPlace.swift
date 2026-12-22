//
//  RadarPlace.swift
//  RadarSDK
//
//  Created by Alan Charles on 3/19/26.
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import Foundation

struct RadarPlaceSwift: Codable, Sendable {
    let id: String
    let name: String
    let categories: [String]
    let location: RadarCoordinate
    let group: String?
    let geometryRadius: Double?

    enum CodingKeys: String, CodingKey {
        case id = "_id"
        case name
        case categories
        case location
        case group
        case geometryRadius
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        name = try container.decodeIfPresent(String.self, forKey: .name) ?? ""
        categories = try container.decodeIfPresent([String].self, forKey: .categories) ?? []
        group = try container.decodeIfPresent(String.self, forKey: .group)
        geometryRadius = try container.decodeIfPresent(Double.self, forKey: .geometryRadius)

        let geoJSON = try container.decode(GeoJSONPoint.self, forKey: .location)
        location = RadarCoordinate(latitude: geoJSON.coordinates[1], longitude: geoJSON.coordinates[0])
    }

    init(id: String, name: String, categories: [String], location: RadarCoordinate, group: String?, geometryRadius: Double? = nil) {
        self.id = id
        self.name = name
        self.categories = categories
        self.location = location
        self.group = group
        self.geometryRadius = geometryRadius
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(categories, forKey: .categories)
        try container.encodeIfPresent(group, forKey: .group)
        try container.encodeIfPresent(geometryRadius, forKey: .geometryRadius)
        try container.encode(
            GeoJSONPoint(coordinates: [location.longitude, location.latitude]),
            forKey: .location
        )
    }
}

private struct GeoJSONPoint: Codable, Sendable {
    let coordinates: [Double]
}

/// Represents a place.
///
/// - SeeAlso: https://radar.com/documentation/places
@objc(RadarPlace)
@objcMembers
public final class RadarPlace: NSObject {
    /// The Radar ID of the place.
    public let _id: String  // swiftlint:disable:this identifier_name
    /// The name of the place.
    public let name: String
    /// The categories of the place. For a full list of categories, see https://radar.com/documentation/places/categories.
    ///
    /// - SeeAlso: https://radar.com/documentation/places/categories
    public let categories: [String]
    /// The chain of the place, if known. May be `nil` for places without a chain. For a full list of chains, see https://radar.com/documentation/places/chains.
    ///
    /// - SeeAlso: https://radar.com/documentation/places/chains
    public let chain: RadarChain?
    /// The location of the place.
    public let location: RadarCoordinate
    /// The group for the place, if any. For a full list of groups, see https://radar.com/documentation/places/groups.
    ///
    /// - SeeAlso: https://radar.com/documentation/places/groups
    public let group: String?
    /// The metadata for the place, if part of a group. For details of metadata fields see https://radar.com/documentation/places/groups.
    ///
    /// - SeeAlso: https://radar.com/documentation/places/groups
    public let metadata: [AnyHashable: Any]?
    /// The address of the place.
    public let address: RadarAddress?

    public override convenience init() {
        self.init(id: "", name: "", categories: [], chain: nil, location: RadarCoordinate(), group: nil, metadata: nil, address: nil)
    }

    init(
        id: String, name: String, categories: [String]?, chain: RadarChain?, location: RadarCoordinate,
        group: String?, metadata: [AnyHashable: Any]?, address: RadarAddress?
    ) {
        _id = id
        self.name = name
        self.categories = categories ?? []
        self.chain = chain
        self.location = location
        self.group = group
        self.metadata = metadata
        self.address = address
    }

    convenience init?(object: Any) {
        guard let dict = object as? NSDictionary, let id = dict["_id"] as? String,
            let name = dict["name"] as? String,
            let location = RadarCoordinate(modelPoint: dict["location"])
        else { return nil }
        // Casting the whole array would drop every category when one element is not a string.
        let categories = (dict["categories"] as? NSArray)?.compactMap { $0 as? String }
        self.init(
            id: id, name: name, categories: categories,
            chain: dict["chain"].flatMap(RadarChain.init(object:)), location: location,
            group: dict["group"] as? String, metadata: dict["metadata"] as? [AnyHashable: Any],
            address: dict["address"].flatMap(RadarAddress.init(object:)))
    }

    @objc(placesFromObject:)
    static func places(from object: Any) -> [RadarPlace]? {
        guard let items = object as? [Any] else { return nil }
        return items.map(RadarPlace.init(object:)) as? [RadarPlace]
    }

    /// Returns a boolean indicating whether the place is part of the specified chain.
    ///
    /// - Returns: A boolean indicating whether the place is part of the specified chain.
    public func isChain(_ slug: String?) -> Bool {
        guard let slug else { return false }
        return chain?.slug == slug
    }

    /// Returns a boolean indicating whether the place has the specified category.
    ///
    /// - Returns: A boolean indicating whether the place has the specified category.
    public func hasCategory(_ category: String?) -> Bool {
        guard let category else { return false }
        return categories.contains(category)
    }

    @objc(arrayForPlaces:)
    public static func array(for places: [RadarPlace]?) -> [[AnyHashable: Any]]? {
        places?.map { $0.dictionaryValue() }
    }

    public func dictionaryValue() -> [AnyHashable: Any] {
        var dict: [AnyHashable: Any] = ["_id": _id, "name": name, "categories": categories, "location": location.dictionaryValue()]
        dict["chain"] = chain?.dictionaryValue()
        dict["group"] = group
        dict["metadata"] = metadata
        dict["address"] = address?.dictionaryValue()
        return dict
    }
}
