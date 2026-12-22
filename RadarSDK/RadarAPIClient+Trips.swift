//
//  RadarAPIClient+Trips.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation

extension RadarAPIClient {

    @objc(createTripWithOptions:completionHandler:)
    func createTrip(options: RadarTripOptions?, completionHandler: @escaping RadarTripAPICompletionHandler) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil, nil)
        }
        guard let options, !options.externalId.isEmpty else {
            return completionHandler(.errorBadRequest, nil, nil)
        }

        var params = Self.tripParams(options)
        params["userId"] = RadarSettings.userId
        params["externalId"] = options.externalId
        if let legs = options.legs, !legs.isEmpty {
            params["legs"] = RadarTripLeg.array(for: legs)
        }

        let url = Self.encodedURL("\(RadarSettings.host)/v1/trips")
        apiHelper.request(
            withMethod: "POST", url: url, headers: Self.headers(publishableKey: publishableKey), params: params,
            logPayload: true, completionHandler: Self.tripCompletion(completionHandler))
    }

    @objc(updateTripWithOptions:status:completionHandler:)
    func updateTrip(
        options: RadarTripOptions?,
        status: RadarTripStatus,
        completionHandler: @escaping RadarTripAPICompletionHandler
    ) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil, nil)
        }
        guard let options, !options.externalId.isEmpty else {
            return completionHandler(.errorBadRequest, nil, nil)
        }

        // Unlike createTrip, doesn't send the externalId in the body.
        var params = Self.tripParams(options)
        params["userId"] = RadarSettings.userId
        if status != .unknown {
            params["status"] = Radar.stringForTripStatus(status)
        }

        let url = Self.encodedURL("\(RadarSettings.host)/v1/trips/\(options.externalId)/update")
        apiHelper.request(
            withMethod: "PATCH", url: url, headers: Self.headers(publishableKey: publishableKey), params: params,
            logPayload: true, completionHandler: Self.tripCompletion(completionHandler))
    }

    @objc(updateTripLegWithTripId:legId:status:completionHandler:)
    func updateTripLeg(
        // Optional because Objective-C callers can pass nil, which the request rejects.
        tripId: String?,
        legId: String?,
        status: RadarTripLegStatus,
        completionHandler: @escaping RadarTripLegAPICompletionHandler
    ) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil, nil, nil)
        }
        guard let tripId, let legId else {
            return completionHandler(.errorBadRequest, nil, nil, nil)
        }

        let params = ["status": RadarTripLeg.string(for: status)]

        let url = Self.encodedURL("\(RadarSettings.host)/v1/trips/\(tripId)/legs/\(legId)")
        apiHelper.request(
            withMethod: "PATCH", url: url, headers: Self.headers(publishableKey: publishableKey), params: params,
            logPayload: true
        ) { status, res, _ in
            guard status == .success, let res else {
                return completionHandler(status, nil, nil, nil)
            }

            let trip = res["trip"].flatMap { RadarTrip(object: $0) }
            let leg = RadarTripLeg.leg(fromDictionary: res["leg"])
            let events = RadarEvent.events(from: res["events"])
            if let events, !events.isEmpty {
                Self.objc?.delegateDidReceiveEvents(events, user: nil)
            }

            completionHandler(.success, trip, leg, events)
        }
    }

    @objc(reorderTripLegsWithTripId:legIds:completionHandler:)
    func reorderTripLegs(
        // Optional because Objective-C callers can pass nil, which the request rejects.
        tripId: String?,
        legIds: [String]?,
        completionHandler: @escaping RadarTripAPICompletionHandler
    ) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil, nil)
        }
        guard let tripId, let legIds, !legIds.isEmpty else {
            return completionHandler(.errorBadRequest, nil, nil)
        }

        let url = Self.encodedURL("\(RadarSettings.host)/v1/trips/\(tripId)/legs")
        apiHelper.request(
            withMethod: "PUT", url: url, headers: Self.headers(publishableKey: publishableKey),
            params: ["legs": legIds], logPayload: true, completionHandler: Self.tripCompletion(completionHandler))
    }

    /// The fields that createTrip and updateTrip both send.
    private static func tripParams(_ options: RadarTripOptions) -> [String: Any] {
        var params: [String: Any] = [:]
        params["metadata"] = options.metadata
        params["destinationGeofenceTag"] = options.destinationGeofenceTag
        params["destinationGeofenceExternalId"] = options.destinationGeofenceExternalId
        params["mode"] = Radar.stringForMode(options.mode)
        if let scheduledArrivalAt = options.scheduledArrivalAt {
            params["scheduledArrivalAt"] = RadarUtils.isoDateFormatter.string(from: scheduledArrivalAt)
        }
        if options.approachingThreshold > 0 {
            params["approachingThreshold"] = "\(options.approachingThreshold)"
        }
        return params
    }

    /// Parses the trip and events of a trip response, and sends the events to the delegate.
    private static func tripCompletion(
        _ completionHandler: @escaping RadarTripAPICompletionHandler
    ) -> RadarAPIHelper.Completion {
        return { status, res, _ in
            guard status == .success, let res else {
                return completionHandler(status, nil, nil)
            }

            let trip = res["trip"].flatMap { RadarTrip(object: $0) }
            let events = RadarEvent.events(from: res["events"])
            if let events, !events.isEmpty {
                objc?.delegateDidReceiveEvents(events, user: nil)
            }

            completionHandler(.success, trip, events)
        }
    }
}
