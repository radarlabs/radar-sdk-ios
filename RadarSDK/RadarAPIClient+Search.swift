//
//  RadarAPIClient+Search.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import Foundation

extension RadarAPIClient {

    // MARK: - Context

    @objc(getContextForLocation:completionHandler:)
    func getContext(location: CLLocation, completionHandler: @escaping RadarContextAPICompletionHandler) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil, nil)
        }

        let query = String(format: "coordinates=%.06f,%.06f", location.coordinate.latitude, location.coordinate.longitude)
        // The Objective-C client didn't percent-encode this URL.
        let url = "\(RadarSettings.host)/v1/context?\(query)"

        apiHelper.request(
            withMethod: "GET", url: url, headers: Self.headers(publishableKey: publishableKey), params: nil,
            logPayload: true
        ) { status, res, _ in
            guard status == .success, let res else {
                return completionHandler(status, nil, nil)
            }

            if let context = res["context"].flatMap({ RadarContext(object: $0) }) {
                return completionHandler(.success, res, context)
            }

            completionHandler(.errorServer, nil, nil)
        }
    }

    // MARK: - Places and geofences

    @objc(searchPlacesNear:radius:chains:chainMetadata:categories:groups:countryCodes:limit:completionHandler:)
    func searchPlaces(  // swiftlint:disable:this function_parameter_count
        near: CLLocation,
        radius: Int32,
        chains: [Any]?,
        chainMetadata: [String: String]?,
        categories: [Any]?,
        groups: [Any]?,
        countryCodes: [Any]?,
        limit: Int32,
        completionHandler: @escaping RadarSearchPlacesAPICompletionHandler
    ) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil, nil)
        }

        var query = String(format: "near=%.06f,%.06f", near.coordinate.latitude, near.coordinate.longitude)
        query += "&radius=\(radius)"
        query += "&limit=\(min(limit, 100))"
        if let chains, !chains.isEmpty {
            query += "&chains=\(Self.joined(chains))"
        }
        if let categories, !categories.isEmpty {
            query += "&categories=\(Self.joined(categories))"
        }
        if let groups, !groups.isEmpty {
            query += "&groups=\(Self.joined(groups))"
        }
        if let countryCodes, !countryCodes.isEmpty {
            query += "&country=\(Self.joined(countryCodes))"
        }
        for (key, value) in chainMetadata ?? [:] {
            query += "&chainMetadata[\(key)]=\"\(value)\""
        }

        let url = Self.encodedURL("\(RadarSettings.host)/v1/search/places?\(query)")
        apiHelper.request(
            withMethod: "GET", url: url, headers: Self.headers(publishableKey: publishableKey), params: nil,
            logPayload: true
        ) { status, res, _ in
            guard status == .success, let res else {
                return completionHandler(status, nil, nil)
            }

            if let places = Self.objc?.places(fromObject: res["places"]) {
                return completionHandler(.success, res, places)
            }

            completionHandler(.errorServer, nil, nil)
        }
    }

    @objc(searchGeofencesNear:radius:tags:metadata:limit:includeGeometry:completionHandler:)
    func searchGeofences(  // swiftlint:disable:this function_parameter_count
        near: CLLocation,
        radius: Int32,
        tags: [Any]?,
        metadata: [AnyHashable: Any]?,
        limit: Int32,
        includeGeometry: Bool,
        completionHandler: @escaping RadarSearchGeofencesAPICompletionHandler
    ) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil, nil)
        }

        var query = String(format: "near=%.06f,%.06f", near.coordinate.latitude, near.coordinate.longitude)
        if radius > 0 {
            query += "&radius=\(radius)"
        }
        query += "&limit=\(min(limit, 1000))"
        if let tags, !tags.isEmpty {
            query += "&tags=\(Self.joined(tags))"
        }
        for (key, value) in metadata ?? [:] {
            query += "&metadata[\(key)]=\(value)"
        }
        query += "&includeGeometry=\(includeGeometry ? "true" : "false")"

        let url = Self.encodedURL("\(RadarSettings.host)/v1/search/geofences?\(query)")
        apiHelper.request(
            withMethod: "GET", url: url, headers: Self.headers(publishableKey: publishableKey), params: nil,
            logPayload: true
        ) { status, res, _ in
            guard status == .success, let res else {
                return completionHandler(status, nil, nil)
            }

            if let geofences = Self.objc?.geofences(fromObject: res["geofences"]) {
                return completionHandler(.success, res, geofences)
            }

            completionHandler(.errorServer, nil, nil)
        }
    }

    /// `values` joined with commas, as `-[NSArray componentsJoinedByString:]` joins them.
    static func joined(_ values: [Any]) -> String {
        values.map { "\($0)" }.joined(separator: ",")
    }

    // MARK: - Beacons

    @objc(searchBeaconsNear:radius:limit:completionHandler:)
    func searchBeacons(
        near: CLLocation,
        radius: Int32,
        limit: Int32,
        completionHandler: @escaping RadarSearchBeaconsAPICompletionHandler
    ) {
        searchBeacons(near: near, radius: radius, limit: limit, traceSpan: nil, completionHandler: completionHandler)
    }

    /// Creates the request's client span as a child of `traceSpan`. A nil `traceSpan` means the call isn't traced.
    @objc(searchBeaconsNear:radius:limit:traceSpan:completionHandler:)
    func searchBeacons(
        near: CLLocation,
        radius: Int32,
        limit: Int32,
        traceSpan: RadarTraceSpan?,
        completionHandler: @escaping RadarSearchBeaconsAPICompletionHandler
    ) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil, nil, nil)
        }

        var query = String(format: "near=%.06f,%.06f", near.coordinate.latitude, near.coordinate.longitude)
        query += "&radius=\(radius)"
        query += "&limit=\(min(limit, 100))"
        // Only iBeacons. CoreLocation can only range and monitor iBeacons. The server filters by type before applying
        // `limit`, so other beacon types can't crowd iBeacons out of the results.
        query += "&type=ibeacon"

        let url = Self.encodedURL("\(RadarSettings.host)/v1/search/beacons?\(query)")
        apiHelper.request(
            withMethod: "GET", url: url, headers: Self.headers(publishableKey: publishableKey), params: nil,
            logPayload: true, prepareRequest: nil, preparationFailureHandler: nil,
            trace: traceSpan?.child("GET /v1/search/beacons", kind: .client)
        ) { status, res, _ in
            guard status == .success, let res else {
                return completionHandler(status, nil, nil, nil)
            }

            let beacons = Self.objc?.beacons(fromObject: res["beacons"])

            var beaconUUIDs: [String] = []
            let meta = res["meta"] as? [AnyHashable: Any]
            let settings = meta?["settings"] as? [AnyHashable: Any]
            if let beaconSettings = settings?["beacons"] as? [AnyHashable: Any] {
                let uuids = beaconSettings["uuids"] as? [Any] ?? []
                beaconUUIDs = uuids.compactMap { $0 as? String }.filter { !$0.isEmpty }
                RadarSettings.beaconUUIDs = beaconUUIDs
            }

            completionHandler(.success, res, beacons, beaconUUIDs)
        }
    }

    // Used by RadarNearbyBeaconSearch. The callback version above is still used by trackVerified, trackOnce, and
    // background tracking. Keep the request and the beaconUUIDs side effect in sync with it until those callers
    // move to async, then delete the callback version.
    struct SearchBeaconsResponse {
        let beacons: [RadarBeaconSwift]
        let uuids: [String]
    }

    func searchBeacons(near location: CLLocation, radius: Int, limit: Int) async throws -> SearchBeaconsResponse {
        let query = [
            URLQueryItem(
                name: "near",
                value: String(format: "%.06f,%.06f", location.coordinate.latitude, location.coordinate.longitude)
            ),
            URLQueryItem(name: "radius", value: "\(radius)"),
            URLQueryItem(name: "limit", value: "\(min(limit, 100))"),
            // Only iBeacons. CoreLocation can only range iBeacons, and Eddystone and Radar UWB
            // beacons have no uuid/major/minor, so they can't be decoded as RadarBeaconSwift. The
            // server filters by type before applying `limit`, so the limit counts only iBeacons.
            URLQueryItem(name: "type", value: "ibeacon"),
        ]

        let (data, response) = try await asyncAPIHelper.radarRequest(method: "GET", url: "search/beacons", query: query)

        try assertResponseCode(response.statusCode, data: data)

        guard let res = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw APIError(data: data, response: response, message: "Failed to parse search beacons response")
        }

        // Decode each beacon on its own, so one that can't be decoded doesn't drop the rest.
        let beacons = (res["beacons"] as? [[String: Any]] ?? []).compactMap { dict -> RadarBeaconSwift? in
            guard let jsonData = try? JSONSerialization.data(withJSONObject: dict) else { return nil }
            return try? JSONDecoder().decode(RadarBeaconSwift.self, from: jsonData)
        }

        var uuids: [String] = []
        if let meta = res["meta"] as? [String: Any],
            let settings = meta["settings"] as? [String: Any],
            let beaconSettings = settings["beacons"] as? [String: Any]
        {
            uuids = (beaconSettings["uuids"] as? [String] ?? []).filter { !$0.isEmpty }
            RadarSettings.beaconUUIDs = uuids
        }

        return SearchBeaconsResponse(beacons: beacons, uuids: uuids)
    }
}
