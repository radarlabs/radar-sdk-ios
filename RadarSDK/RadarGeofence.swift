//
//  RadarGeofence.swift
//  RadarSDK
//
//  Copyright © 2019 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import Foundation

// MARK: - Sync Region Types

enum RadarGeofenceGeometrySwift: Codable, Sendable, Equatable {
    case circle(center: RadarCoordinate, radius: Double)
    case polygon(coordinates: [RadarCoordinate], center: RadarCoordinate, radius: Double)

    var center: RadarCoordinate {
        switch self {
        case .circle(let center, _): return center
        case .polygon(_, let center, _): return center
        }
    }

    var radius: Double {
        switch self {
        case .circle(_, let radius): return radius
        case .polygon(_, _, let radius): return radius
        }
    }

    static func == (lhs: RadarGeofenceGeometrySwift, rhs: RadarGeofenceGeometrySwift) -> Bool {
        switch (lhs, rhs) {
        case let (
            .circle(lhsCenter, lhsRadius),
            .circle(rhsCenter, rhsRadius)
        ):
            return lhsCenter.valueEquals(rhsCenter) && lhsRadius == rhsRadius
        case let (
            .polygon(_, lhsCenter, lhsRadius),
            .polygon(_, rhsCenter, rhsRadius)
        ):
            // maybe this should check for coordinates match as well, but for notification purposes, center + radius is enough
            return lhsCenter.valueEquals(rhsCenter) && lhsRadius == rhsRadius
        default:
            return false
        }
    }
}

struct RadarGeofenceSwift: Codable, Sendable, Equatable {
    let id: String
    let description: String
    let tag: String?
    let externalId: String?
    let geometry: RadarGeofenceGeometrySwift
    let dwellThreshold: Double?
    let geofenceStopDetection: Bool?
    let metadata: [String: RadarMetadataValue]?
    let operatingHours: [String: [[String]]]?

    enum CodingKeys: String, CodingKey {
        case id = "_id"
        case description
        case tag
        case externalId
        case type
        case geometryRadius
        case geometryCenter
        case geometry
        case dwellThreshold
        case stopDetection
        case metadata
        case operatingHours
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        description = try container.decodeIfPresent(String.self, forKey: .description) ?? ""
        tag = try container.decodeIfPresent(String.self, forKey: .tag)
        externalId = try container.decodeIfPresent(String.self, forKey: .externalId)
        dwellThreshold = try container.decodeIfPresent(Double.self, forKey: .dwellThreshold)
        geofenceStopDetection = try container.decodeIfPresent(Bool.self, forKey: .stopDetection)

        let type = try container.decodeIfPresent(String.self, forKey: .type) ?? ""
        let radius = try container.decodeIfPresent(Double.self, forKey: .geometryRadius) ?? 0
        let center =
            try container.decodeIfPresent(GeoJSONPoint.self, forKey: .geometryCenter)
            .map { RadarCoordinate(latitude: $0.coordinates[1], longitude: $0.coordinates[0]) }
            ?? RadarCoordinate(latitude: 0, longitude: 0)

        switch type.lowercased() {
        case "polygon", "isochrone":
            let geoJSON = try container.decodeIfPresent(GeoJSONPolygon.self, forKey: .geometry)
            let coords =
                geoJSON?.coordinates.first?.map {
                    RadarCoordinate(latitude: $0[1], longitude: $0[0])
                } ?? []
            geometry = .polygon(coordinates: coords, center: center, radius: radius)
        default:
            geometry = .circle(center: center, radius: radius)
        }

        metadata = try container.decodeIfPresent([String: RadarMetadataValue].self, forKey: .metadata)
        operatingHours = try container.decodeIfPresent([String: [[String]]].self, forKey: .operatingHours)
    }

    init(
        id: String, description: String, tag: String?, externalId: String?,
        geometry: RadarGeofenceGeometrySwift, dwellThreshold: Double?, geofenceStopDetection: Bool?,
        metadata: [String: RadarMetadataValue]?,
        operatingHours: [String: [[String]]]? = nil
    ) {
        self.id = id
        self.description = description
        self.tag = tag
        self.externalId = externalId
        self.geometry = geometry
        self.dwellThreshold = dwellThreshold
        self.geofenceStopDetection = geofenceStopDetection
        self.metadata = metadata
        self.operatingHours = operatingHours
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(description, forKey: .description)
        try container.encodeIfPresent(tag, forKey: .tag)
        try container.encodeIfPresent(externalId, forKey: .externalId)
        try container.encodeIfPresent(dwellThreshold, forKey: .dwellThreshold)
        try container.encodeIfPresent(geofenceStopDetection, forKey: .stopDetection)

        switch geometry {
        case .circle(let center, let radius):
            try container.encode("circle", forKey: .type)
            try container.encode(radius, forKey: .geometryRadius)
            try container.encode(GeoJSONPoint(coordinates: [center.longitude, center.latitude]), forKey: .geometryCenter)
        case .polygon(let coords, let center, let radius):
            try container.encode("polygon", forKey: .type)
            try container.encode(radius, forKey: .geometryRadius)
            try container.encode(GeoJSONPoint(coordinates: [center.longitude, center.latitude]), forKey: .geometryCenter)
            let ring = coords.map { [$0.longitude, $0.latitude] }
            try container.encode(GeoJSONPolygon(coordinates: [ring]), forKey: .geometry)
        }

        try container.encodeIfPresent(metadata, forKey: .metadata)
        try container.encodeIfPresent(operatingHours, forKey: .operatingHours)
    }
}

private struct GeoJSONPoint: Codable, Sendable {
    let coordinates: [Double]
}

private struct GeoJSONPolygon: Codable, Sendable {
    let coordinates: [[[Double]]]
}

enum RadarMetadataValue: Codable, Sendable, Hashable {
    case string(String)
    case int(Int)
    case double(Double)
    case bool(Bool)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let v = try? container.decode(Bool.self) {
            self = .bool(v)
        } else if let v = try? container.decode(Int.self) {
            self = .int(v)
        } else if let v = try? container.decode(Double.self) {
            self = .double(v)
        } else if let v = try? container.decode(String.self) {
            self = .string(v)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unsupported metadata value type")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .string(let v): try container.encode(v)
        case .int(let v): try container.encode(v)
        case .double(let v): try container.encode(v)
        case .bool(let v): try container.encode(v)
        }
    }

    func string() -> String? {
        if case let .string(value) = self {
            return value
        } else {
            return nil
        }
    }

    var anyValue: Any {
        switch self {
        case .string(let value): return value
        case .int(let value): return value
        case .double(let value): return value
        case .bool(let value): return value
        }
    }
}

/// Represents a geofence.
///
/// - SeeAlso: https://radar.com/documentation/geofences
@objc(RadarGeofence)
@objcMembers
public final class RadarGeofence: NSObject {
    /// The Radar ID of the geofence.
    public var _id: String { identifier ?? "" }  // swiftlint:disable:this identifier_name
    /// The geofence description. This differs from NSObject.description.
    public var __description: String { geofenceDescription ?? "" }  // swiftlint:disable:this identifier_name
    /// The tag of the geofence.
    public let tag: String?
    /// The external ID of the geofence.
    public let externalId: String?
    /// The optional custom key-value pairs for the geofence.
    public let metadata: [AnyHashable: Any]?
    /// The geometry of the geofence. Cast it to RadarCircleGeometry or RadarPolygonGeometry.
    public let geometry: RadarGeofenceGeometry
    /// The optional operating hours for the geofence.
    public let operatingHours: RadarOperatingHours?
    /// The optional dwell threshold for the geofence.
    public let dwellThreshold: NSNumber?
    /// The optional stop detection value for the geofence.
    public let geofenceStopDetection: NSNumber?
    /// The active indoor model ID if a model exists.
    public let activeIndoorModelId: String?

    // Partial responses must omit missing fields when we send them back.
    private let identifier: String?
    private let geofenceDescription: String?

    public override convenience init() {
        self.init(
            id: nil, description: nil, tag: nil, externalId: nil, metadata: nil, operatingHours: nil,
            geometry: RadarGeofenceGeometry(), dwellThreshold: nil, geofenceStopDetection: nil, activeIndoorModelId: nil)!
    }

    init?(
        id: String?, description: String?, tag: String?, externalId: String?, metadata: [AnyHashable: Any]?,
        operatingHours: RadarOperatingHours?, geometry: RadarGeofenceGeometry, dwellThreshold: NSNumber?,
        geofenceStopDetection: NSNumber?, activeIndoorModelId: String?
    ) {
        identifier = id
        geofenceDescription = description
        self.tag = tag
        self.externalId = externalId
        self.metadata = metadata
        self.operatingHours = operatingHours
        self.geometry = geometry
        self.dwellThreshold = dwellThreshold
        self.geofenceStopDetection = geofenceStopDetection
        self.activeIndoorModelId = activeIndoorModelId
    }

    convenience init?(object: Any) {
        guard let dict = object as? NSDictionary, let geometry = Self.geometry(from: dict) else { return nil }
        self.init(
            id: dict["_id"] as? String, description: dict["description"] as? String,
            tag: dict["tag"] as? String, externalId: dict["externalId"] as? String,
            metadata: dict["metadata"] as? [AnyHashable: Any],
            operatingHours: (dict["operatingHours"] as? NSDictionary).map(RadarOperatingHours.init(dictionary:)),
            geometry: geometry, dwellThreshold: dict["dwellThreshold"] as? NSNumber,
            geofenceStopDetection: dict["stopDetection"] as? NSNumber, activeIndoorModelId: dict["activeIndoorModelId"] as? String)
    }

    private static func geometry(from dict: NSDictionary) -> RadarGeofenceGeometry? {
        guard let type = dict["type"] as? String else { return RadarGeofenceGeometry() }
        var center = RadarCoordinate()
        var radius = 0.0
        if let value = dict["geometryRadius"] as? NSNumber, let point = dict["geometryCenter"] as? NSDictionary {
            guard let coordinate = RadarCoordinate(modelPoint: point) else { return nil }
            center = coordinate
            radius = Double(value.floatValue)
        }
        switch type {
        case "circle", "Circle":
            return RadarCircleGeometry(center: center, radius: radius)
        case "polygon", "Polygon", "isochrone":
            return RadarPolygonGeometry(coordinates: polygonCoordinates(dict["geometry"]), center: center, radius: radius)
        default:
            return RadarGeofenceGeometry()
        }
    }

    private static func polygonCoordinates(_ object: Any?) -> [RadarCoordinate]? {
        guard let geometry = object as? NSDictionary, let rings = geometry["coordinates"] as? [[[NSNumber]]],
            rings.count == 1, let ring = rings.first
        else { return nil }
        var coordinates: [RadarCoordinate] = []
        for pair in ring {
            guard pair.count == 2 else { return nil }
            coordinates.append(RadarCoordinate(latitude: Double(pair[1].floatValue), longitude: Double(pair[0].floatValue)))
        }
        return coordinates
    }

    @objc(geofencesFromObject:)
    static func geofences(from object: Any?) -> [RadarGeofence]? {
        guard let items = object as? [Any] else { return nil }
        return items.map(RadarGeofence.init(object:)) as? [RadarGeofence]
    }

    @objc(arrayForGeofences:)
    public static func array(for geofences: [RadarGeofence]?) -> [[AnyHashable: Any]]? {
        geofences?.map { $0.dictionaryValue() }
    }

    public func dictionaryValue() -> [AnyHashable: Any] {
        var dict: [AnyHashable: Any] = [:]
        dict["_id"] = identifier
        dict["description"] = geofenceDescription
        dict["tag"] = tag
        dict["externalId"] = externalId
        dict["metadata"] = metadata
        dict["operatingHours"] = operatingHours?.hours
        dict["dwellThreshold"] = dwellThreshold
        dict["stopDetection"] = geofenceStopDetection
        if let circle = geometry as? RadarCircleGeometry {
            dict["type"] = "Circle"
            dict["geometryRadius"] = circle.radius
            dict["geometryCenter"] = circle.center.dictionaryValue()
        } else if let polygon = geometry as? RadarPolygonGeometry {
            dict["type"] = "Polygon"
            dict["geometryRadius"] = polygon.radius
            dict["geometryCenter"] = polygon.center.dictionaryValue()
            if let ring = polygon._coordinates {
                let coordinates = [ring.map { [$0.longitude, $0.latitude] }]
                dict["coordinates"] = coordinates
                dict["geometry"] = ["type": "Polygon", "coordinates": coordinates] as [String: Any]
            }
        }
        return dict
    }
}
