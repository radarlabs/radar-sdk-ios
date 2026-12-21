//
//  RadarAPIClient+Geocoding.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import Foundation

extension RadarAPIClient {

    @objc(geocodeAddress:layers:countries:completionHandler:)
    func geocode(
        address query: String,
        layers: [String]?,
        countries: [String]?,
        completionHandler: @escaping RadarGeocodeAPICompletionHandler
    ) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil, nil)
        }

        var queryString = "query=\(query)"
        if let layers, !layers.isEmpty {
            queryString += "&layers=\(layers.joined(separator: ","))"
        }
        if let countries, !countries.isEmpty {
            queryString += "&country=\(countries.joined(separator: ","))"
        }

        let url = Self.encodedURL("\(RadarSettings.host)/v1/geocode/forward?\(queryString)")
        apiHelper.request(
            withMethod: "GET", url: url, headers: Self.headers(publishableKey: publishableKey), params: nil,
            logPayload: true, completionHandler: Self.addressesCompletion(completionHandler))
    }

    @objc(reverseGeocodeLocation:layers:completionHandler:)
    func reverseGeocode(
        location: CLLocation,
        layers: [String]?,
        completionHandler: @escaping RadarGeocodeAPICompletionHandler
    ) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil, nil)
        }

        var queryString = String(
            format: "coordinates=%.06f,%.06f", location.coordinate.latitude, location.coordinate.longitude)
        if let layers, !layers.isEmpty {
            queryString += "&layers=\(layers.joined(separator: ","))"
        }

        let url = Self.encodedURL("\(RadarSettings.host)/v1/geocode/reverse?\(queryString)")
        apiHelper.request(
            withMethod: "GET", url: url, headers: Self.headers(publishableKey: publishableKey), params: nil,
            logPayload: true, completionHandler: Self.addressesCompletion(completionHandler))
    }

    @objc(ipGeocodeWithCompletionHandler:)
    func ipGeocode(completionHandler: @escaping RadarIPGeocodeAPICompletionHandler) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil, nil, false, nil)
        }

        // The Objective-C client didn't percent-encode this URL.
        let url = "\(RadarSettings.host)/v1/geocode/ip"
        apiHelper.request(
            withMethod: "GET", url: url, headers: Self.headers(publishableKey: publishableKey), params: nil,
            logPayload: true
        ) { status, res, error in
            guard status == .success, let res else {
                return completionHandler(status, nil, nil, false, error)
            }

            let address = res["address"].flatMap { RadarAddress(object: $0) }
            let proxy = (res["proxy"] as? NSNumber)?.boolValue ?? false
            if let address {
                return completionHandler(.success, res, address, proxy, nil)
            }

            completionHandler(.errorServer, nil, nil, false, nil)
        }
    }
}
