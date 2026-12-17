//
//  RadarAPIClient+Routing.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import Foundation

extension RadarAPIClient {

    @objc(getDistanceFromOrigin:destination:modes:units:geometryPoints:completionHandler:)
    func getDistance(  // swiftlint:disable:this function_parameter_count
        origin: CLLocation,
        destination: CLLocation,
        modes: RadarRouteMode,
        units: RadarRouteUnits,
        geometryPoints: Int32,
        completionHandler: @escaping RadarDistanceAPICompletionHandler
    ) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil, nil)
        }

        var query = String(format: "origin=%.06f,%.06f", origin.coordinate.latitude, origin.coordinate.longitude)
        query += String(
            format: "&destination=%.06f,%.06f", destination.coordinate.latitude, destination.coordinate.longitude)
        let modeNames: [(RadarRouteMode, String)] = [
            (.foot, "foot"), (.bike, "bike"), (.car, "car"), (.truck, "truck"), (.motorbike, "motorbike"),
        ]
        query += "&modes=\(modeNames.filter { modes.contains($0.0) }.map(\.1).joined(separator: ","))"
        query += "&units=\(units == .metric ? "metric" : "imperial")"
        if geometryPoints > 1 {
            query += "&geometryPoints=\(geometryPoints)"
        }
        query += "&geometry=linestring"

        let url = Self.encodedURL("\(RadarSettings.host)/v1/route/distance?\(query)")
        apiHelper.request(
            withMethod: "GET", url: url, headers: Self.headers(publishableKey: publishableKey), params: nil,
            logPayload: true
        ) { status, res, _ in
            guard status == .success, let res else {
                return completionHandler(status, nil, nil)
            }

            if let routes = res["routes"].flatMap({ RadarRoutes(object: $0) }) {
                return completionHandler(.success, res, routes)
            }

            completionHandler(.errorServer, nil, nil)
        }
    }

    @objc(getMatrixFromOrigins:destinations:mode:units:completionHandler:)
    func getMatrix(
        origins: [CLLocation],
        destinations: [CLLocation],
        mode: RadarRouteMode,
        units: RadarRouteUnits,
        completionHandler: @escaping RadarMatrixAPICompletionHandler
    ) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil, nil)
        }

        func coordinates(_ locations: [CLLocation]) -> String {
            locations.map { String(format: "%.06f,%.06f", $0.coordinate.latitude, $0.coordinate.longitude) }
                .joined(separator: "|")
        }
        let modeName: String? =
            switch mode {
            case .foot: "foot"
            case .bike: "bike"
            case .car: "car"
            case .truck: "truck"
            case .motorbike: "motorbike"
            default: nil
            }
        var query = "origins=\(coordinates(origins))"
        query += "&destinations=\(coordinates(destinations))"
        query += "&mode=\(Self.formatted(modeName))"
        query += "&units=\(units == .metric ? "metric" : "imperial")"

        let url = Self.encodedURL("\(RadarSettings.host)/v1/route/matrix?\(query)")
        apiHelper.request(
            withMethod: "GET", url: url, headers: Self.headers(publishableKey: publishableKey), params: nil,
            logPayload: true
        ) { status, res, _ in
            guard status == .success, let res else {
                return completionHandler(status, nil, nil)
            }

            if let matrix = res["matrix"].flatMap({ RadarRouteMatrix(object: $0) }) {
                return completionHandler(.success, res, matrix)
            }

            completionHandler(.errorServer, nil, nil)
        }
    }
}
