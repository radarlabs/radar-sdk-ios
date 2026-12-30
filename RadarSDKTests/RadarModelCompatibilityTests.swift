import CoreLocation
import Testing

@testable import RadarSDK

struct RadarModelCompatibilityTests {
    @Test func placeFields() throws {
        let place = try #require(
            RadarPlace(object: [
                "_id": "1", "name": "Shop", "categories": ["store"],
                "chain": ["slug": "shop", "name": "Shop"],
                "location": ["coordinates": [-73.987654, 40.123456]],
                "metadata": ["key": "value"], "group": "group",
            ]))
        #expect(place.hasCategory("store"))
        #expect(!place.hasCategory(nil))
        #expect(place.isChain("shop"))
        #expect(!place.isChain(nil))
        #expect(place.location.latitude == Double(Float(40.123456)))
        #expect(place.location.longitude == Double(Float(-73.987654)))
        let dict = try #require(RadarPlace.array(for: [place])?.first)
        #expect((dict["chain"] as? [String: Any])?["slug"] as? String == "shop")
        #expect((dict["metadata"] as? [String: String])?["key"] == "value")
        #expect(dict["group"] as? String == "group")
    }

    @Test func missingAndMalformedFields() throws {
        let minimal = ["_id": "1", "name": "Shop"]
        let place = try #require(RadarPlace(object: minimal))
        #expect(place.categories.isEmpty)
        #expect(!place.isChain(nil))
        #expect(place.location.latitude == 0)
        #expect(RadarPlace.places(from: [minimal, ["_id": "2"]]) == nil)
        #expect(RadarPlace(object: ["_id": "1", "name": "Shop", "location": ["coordinates": [1]]]) == nil)
        #expect(RadarBeacon.beacons(from: [[:], ["geometry": ["coordinates": ["x", "y"]]]]) == nil)
        #expect(RadarPlace.array(for: nil) == nil)
        #expect(RadarSegment.array(for: [])?.isEmpty == true)
        #expect(RadarBeacon.array(for: nil) == nil)
    }

    @Test func placeKeepsValidCategories() throws {
        let place = try #require(
            RadarPlace(object: ["_id": "1", "name": "Shop", "categories": ["store", NSNull(), 1, "food"]] as [String: Any]))
        #expect(place.categories == ["store", "food"])
    }

    @Test func beaconIdentityAndSignal() throws {
        let beacon = try #require(
            RadarBeacon(object: [
                "uuid": "ABC", "major": "1", "minor": "2", "metadata": ["key": "value"],
            ]))
        let ranged = RadarBeacon(uuid: "ABC", major: "1", minor: "2", rssi: -70)
        #expect(beacon == ranged)
        #expect(beacon.hash == ranged.hash)
        #expect(beacon != RadarBeacon(uuid: "ABC", major: "1", minor: "3", rssi: -70))
        #expect(beacon.dictionaryValue()["metadata"] as? [String: String] == ["key": "value"])
        #expect(beacon.dictionaryValue()["rssi"] == nil)
        beacon.setRssi(-64)
        let dict = beacon.dictionaryValue()
        #expect(dict["rssi"] as? Int == -64)
        #expect(dict["uuid"] as? String == "abc")
        #expect(dict["type"] as? String == "ibeacon")
        #expect(beacon == ranged)
    }

    @Test func partialRegion() {
        let region = CLBeaconRegion(uuid: UUID(), identifier: "region")
        let beacon = RadarBeacon.from(region)
        let dict = beacon.dictionaryValue()
        #expect(dict["major"] == nil)
        #expect(dict["minor"] == nil)
        #expect(dict["geometry"] == nil)
        #expect(beacon != RadarBeacon.from(region))
    }

    @Test func internalSelectors() {
        #expect(RadarSegment.instancesRespond(to: NSSelectorFromString("initWithDescription:externalId:")))
        #expect(RadarPlace.responds(to: NSSelectorFromString("placesFromObject:")))
        #expect(RadarBeacon.responds(to: NSSelectorFromString("beaconsFromObject:")))
        #expect(RadarBeacon.instancesRespond(to: NSSelectorFromString("setRssi:")))
        #expect(RadarBeacon.instancesRespond(to: NSSelectorFromString("initWithUUID:major:minor:rssi:")))
    }

    @Test func geofenceFields() throws {
        let ring = [[-73.5, 40.25], [-74.0, 41.0], [-73.5, 40.25]]
        let geofence = try #require(
            RadarGeofence(
                object: [
                    "_id": "1", "description": "Store", "type": "isochrone",
                    "geometry": ["coordinates": [ring]], "stopDetection": false,
                    "activeIndoorModelId": "model", "dwellThreshold": 10,
                ] as [String: Any]))
        #expect(geofence.__description == "Store")
        #expect(geofence.activeIndoorModelId == "model")
        let dict = try #require(RadarGeofence.array(for: [geofence])?.first)
        #expect(dict["type"] as? String == "Polygon")
        #expect(dict["coordinates"] as? [[[Double]]] == [ring])
        #expect(dict["stopDetection"] as? Bool == false)
        #expect(dict["activeIndoorModelId"] == nil)
        #expect(RadarGeofence(object: dict)?.dwellThreshold == 10)
    }

    @Test func partialGeofences() throws {
        let partial = try #require(RadarGeofence(object: ["type": "polygon"]))
        #expect((partial.geometry as? RadarPolygonGeometry)?._coordinates == nil)
        #expect(partial.dictionaryValue()["_id"] == nil)
        #expect(RadarGeofence().dictionaryValue().isEmpty)
        #expect(RadarGeofence.array(for: nil) == nil)
        let invalid: [String: Any] = ["type": "circle", "geometryRadius": 1, "geometryCenter": ["coordinates": [1]]]
        #expect(RadarGeofence.geofences(from: [["type": "circle"], invalid]) == nil)
    }

    @MainActor
    @Test func messageCompatibility() throws {
        #expect(NSStringFromClass(RadarInAppMessage.self) == "RadarInAppMessage")
        #expect(RadarInAppMessage().toDictionary().isEmpty)
        let edited = RadarInAppMessage()
        edited.title.text = "Edited"
        #expect(!edited.isEmpty)
        #expect(edited.title.color == .black)
        #expect((edited.toDictionary()["title"] as? [String: String])?["text"] == "Edited")
        // The old Objective-C header did not declare these members.
        #expect(!RadarInAppMessage.instancesRespond(to: NSSelectorFromString("metadata")))
        #expect(!RadarInAppMessage.responds(to: NSSelectorFromString("toDictionary:")))
        let text = ["text": "Hello", "color": "#ff0000"]
        let messages = RadarInAppMessage.fromArray([["title": text], ["title": text, "body": text]])
        #expect(messages.count == 1)
        let message: RadarInAppMessage_Swift = try #require(messages.first)
        #expect(message.toDictionary()["title"] as? [String: String] == text)
    }
}
