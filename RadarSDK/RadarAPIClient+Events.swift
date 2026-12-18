//
//  RadarAPIClient+Events.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation

extension RadarAPIClient {

    @objc(sendEvent:withMetadata:withCampaign:completionHandler:)
    func sendEvent(
        _ conversionName: String,
        withMetadata metadata: [AnyHashable: Any]?,
        withCampaign campaign: Any?,
        completionHandler: @escaping RadarSendEventAPICompletionHandler
    ) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil, nil)
        }

        var params: [String: Any] = [:]
        params["id"] = RadarSettings.id
        params["installId"] = RadarSettings.installId
        params["userId"] = RadarSettings.userId
        params["deviceId"] = Self.objc?.deviceId()
        params["type"] = conversionName
        params["metadata"] = metadata
        // A notification can have a number in place of a campaign ID.
        params["campaign"] = campaign as? String

        let url = Self.encodedURL("\(RadarSettings.host)/v1/events")
        apiHelper.request(
            withMethod: "POST", url: url, headers: Self.headers(publishableKey: publishableKey), params: params,
            logPayload: true
        ) { status, res, _ in
            guard status == .success, let res else {
                return completionHandler(status, nil, nil)
            }

            guard let customEvent = RadarEvent(object: res["event"]) else {
                RadarLogger.shared.log(level: .error, message: "POST /events did not return a new event")
                return completionHandler(.errorServer, nil, nil)
            }

            completionHandler(.success, res, customEvent)
        }
    }

    /// Doesn't report a result.
    @objc(verifyEventId:verification:verifiedPlaceId:)
    func verifyEvent(
        // Optional because Objective-C callers can pass nil, which sends nothing.
        id eventId: String?,
        verification: RadarEventVerification,
        verifiedPlaceId: String?
    ) {
        guard let publishableKey = RadarSettings.publishableKey, let eventId else {
            return
        }

        var params: [String: Any] = ["verification": verification.rawValue]
        params["verifiedPlaceId"] = verifiedPlaceId

        let url = Self.encodedURL("\(RadarSettings.host)/v1/events/\(eventId)/verification")
        apiHelper.request(
            withMethod: "PUT", url: url, headers: Self.headers(publishableKey: publishableKey), params: params,
            logPayload: true, completionHandler: { _, _, _ in })
    }
}
