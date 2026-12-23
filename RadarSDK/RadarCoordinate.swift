import CoreLocation
import Foundation

/// Represents a location coordinate.
@objc(RadarCoordinate)
@objcMembers
public final class RadarCoordinate: NSObject, Codable, Sendable {

    static let codingStrategy = CodingUserInfoKey(rawValue: "coordinateDecodingStrategy")!
    enum CodingStrategy: Sendable {
        case lngLatArray
        case latLngDictionary
    }

    let latitude: Double
    let longitude: Double

    /// The coordinate.
    public var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var clLocationCoordinate2D: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var clLocation: CLLocation {
        CLLocation(latitude: latitude, longitude: longitude)
    }

    init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }

    public init?(coordinate: CLLocationCoordinate2D) {
        self.latitude = coordinate.latitude
        self.longitude = coordinate.longitude
    }

    internal init?(object: Any?) {
        guard let dict = object as? [String: Any] else {
            return nil
        }
        guard let coords = dict["coordinates"] as? [Double] else {
            return nil
        }
        guard coords.count == 2 else {
            return nil
        }
        self.longitude = coords[0]
        self.latitude = coords[1]
    }

    override init() {
        self.latitude = 0
        self.longitude = 0
    }

    internal static func coordinatesFrom(object: Any) -> [RadarCoordinate]? {
        guard let array = object as? [Any] else {
            return nil
        }
        guard let result = array.map(RadarCoordinate.init) as? [RadarCoordinate] else {
            return nil
        }
        return result
    }

    public func dictionaryValue() -> [AnyHashable: Any] {
        return [
            "type": "Point",
            "coordinates": [longitude, latitude],
        ]
    }

    // Matches what Codable synthesis produced for the previous `struct` definition,
    // so persisted state (e.g. RadarSyncState) round-trips unchanged.
    enum CodingKeys: String, CodingKey {
        case latitude
        case longitude
    }

    public init(from decoder: Decoder) throws {
        let strategy = decoder.userInfo[RadarCoordinate.codingStrategy] as? CodingStrategy
        if strategy == CodingStrategy.lngLatArray {
            var container = try decoder.unkeyedContainer()
            self.longitude = try container.decode(Double.self)
            self.latitude = try container.decode(Double.self)
        } else {  // CodingStrategy.LatLngDictionary or default
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.latitude = try container.decode(Double.self, forKey: .latitude)
            self.longitude = try container.decode(Double.self, forKey: .longitude)
        }
    }

    public func encode(to encoder: Encoder) throws {
        let strategy = encoder.userInfo[RadarCoordinate.codingStrategy] as? CodingStrategy
        if strategy == CodingStrategy.lngLatArray {
            var container = encoder.unkeyedContainer()
            try container.encode(longitude)
            try container.encode(latitude)
        } else {  // CodingStrategy.LatLngDictionary or default
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(latitude, forKey: .latitude)
            try container.encode(longitude, forKey: .longitude)
        }
    }

    func valueEquals(_ other: RadarCoordinate) -> Bool {
        return latitude == other.latitude && longitude == other.longitude
    }
}

extension RadarCoordinate {
    // Places and beacons used zero for missing points and rounded both values to Float.
    convenience init?(modelPoint: Any?) {
        guard let point = modelPoint as? NSDictionary else {
            self.init()
            return
        }
        guard let values = point["coordinates"] as? [NSNumber], values.count == 2 else { return nil }
        self.init(latitude: Double(values[1].floatValue), longitude: Double(values[0].floatValue))
    }
}
