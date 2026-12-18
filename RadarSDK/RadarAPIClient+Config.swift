//
//  RadarAPIClient+Config.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation

extension RadarAPIClient {

    @objc(getConfigForUsage:verified:completionHandler:)
    func getConfigForUsage(
        _ usage: String?,
        verified: Bool,
        completionHandler: @escaping RadarConfigAPICompletionHandler
    ) {
        getConfigForUsage(usage, verified: verified, useSecondaryVerifiedHost: false, completionHandler: completionHandler)
    }

    @objc(getConfigForUsage:verified:useSecondaryVerifiedHost:completionHandler:)
    func getConfigForUsage(
        _ usage: String?,
        verified: Bool,
        useSecondaryVerifiedHost: Bool,
        completionHandler: @escaping RadarConfigAPICompletionHandler
    ) {
        getConfigForUsage(
            usage, verified: verified, useSecondaryVerifiedHost: useSecondaryVerifiedHost, traceSpan: nil,
            completionHandler: completionHandler)
    }

    /// Creates the request's client span as a child of `traceSpan`, and sends its traceparent. A nil `traceSpan`
    /// means the call isn't traced.
    @objc(getConfigForUsage:verified:useSecondaryVerifiedHost:traceSpan:completionHandler:)
    func getConfigForUsage(
        _ usage: String?,
        verified: Bool,
        useSecondaryVerifiedHost: Bool,
        traceSpan: RadarTraceSpan?,
        completionHandler: @escaping RadarConfigAPICompletionHandler
    ) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil)
        }

        let sessionId = RadarSettings.sessionId
        var query = "installId=\(RadarSettings.installId)"
        query += "&sessionId=\(sessionId)"
        query += "&id=\(Self.formatted(RadarSettings.id))"
        let locationAuthorization = RadarUtils.locationAuthorization(for: permissionsHelper.currentLocationAuthorizationStatus())
        query += "&locationAuthorization=\(locationAuthorization)"
        let locationAccuracyAuthorization = RadarUtils.locationAccuracyAuthorization(
            for: permissionsHelper.locationAccuracyAuthorization())
        query += "&locationAccuracyAuthorization=\(locationAccuracyAuthorization)"
        query += "&notificationAuthorization=\(RadarState.shared.notificationPermissionGranted ? "true" : "false")"
        if let usage {
            query += "&usage=\(usage)"
        }
        query += "&verified=\(verified ? "true" : "false")"
        query += "&clientSdkConfiguration=\(RadarUtils.dictionaryToJson(RadarSettings.clientSdkConfiguration))"

        let host = Self.host(verified: verified, useSecondaryVerifiedHost: useSecondaryVerifiedHost)
        let url = Self.encodedURL("\(host)/v1/config?\(query)")

        apiHelper.request(
            withMethod: "GET", url: url, headers: Self.headers(publishableKey: publishableKey), params: nil,
            logPayload: true, prepareRequest: nil, preparationFailureHandler: nil,
            trace: traceSpan?.child("GET /v1/config", kind: .client)
        ) { status, res, _ in
            guard let res else {
                return completionHandler(status, nil)
            }

            Self.objc?.flushLogs()
            if status == .success {
                self.applySamplingDecision(
                    sessionId: sessionId, response: res, settingsKey: "sdkConfiguration", traceSpan: traceSpan)
            }

            completionHandler(status, RadarConfig.from(dictionary: res as? [String: Any]))
        }
    }

    static func host(verified: Bool, useSecondaryVerifiedHost: Bool) -> String {
        guard verified else {
            return RadarSettings.host
        }
        return useSecondaryVerifiedHost ? RadarSettings.defaultVerifiedHostSecondary : RadarSettings.verifiedHost
    }

    func getConfig(usage: String?, host: RadarAPIHelper.RadarHost) async throws -> RadarConfig? {
        let params: [URLQueryItem] = [
            "installId": RadarSettings.installId,
            "sessionId": RadarSettings.sessionId,
            "id": RadarSettings.id,
            "locationAuthorization": RadarUtils.locationAuthorization,
            "locationAccuracyAuthorization": RadarUtils.locationAccuracyAuthorization,
            "notificationAuthorization": String(RadarState.shared.notificationPermissionGranted),
            "usage": usage,
            "verified": String(host == .verifiedHost || host == .verifiedSecondaryHost),
            "clientSdkConfiguration": RadarUtils.dictionaryToJson(RadarSettings.clientSdkConfiguration),
        ].compactMap { key, value in
            value != nil ? URLQueryItem(name: key, value: value) : nil
        }

        let (data, response) = try await asyncAPIHelper.radarRequest(host: host, method: "GET", url: "config")

        try assertResponseCode(response.statusCode, data: data)

        let json = try JSONSerialization.jsonObject(with: data, options: []) as? [String: Any]
        return RadarConfig.from(dictionary: json)
    }
}
