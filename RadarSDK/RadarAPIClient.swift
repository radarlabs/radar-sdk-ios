//
//  RadarAPIClient.swift
//  RadarSDK
//
//  Copyright © 2025 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import Foundation

// The completion handlers of the callback requests. `RadarAPIClient+Internal.h` declares the same types for
// Objective-C callers.
typealias RadarTrackAPICompletionHandler = (
    _ status: RadarStatus,
    _ res: [AnyHashable: Any]?,
    _ events: [RadarEvent]?,
    _ user: RadarUser?,
    _ nearbyGeofences: [RadarGeofence]?,
    _ config: RadarConfig?,
    _ token: RadarVerifiedLocationToken?
) -> Void
typealias RadarFlushReplaysAPICompletionHandler = (_ status: RadarStatus, _ res: [AnyHashable: Any]?) -> Void
typealias RadarTripAPICompletionHandler = (_ status: RadarStatus, _ trip: RadarTrip?, _ events: [RadarEvent]?) -> Void
typealias RadarTripLegAPICompletionHandler = (
    _ status: RadarStatus, _ trip: RadarTrip?, _ leg: RadarTripLeg?, _ events: [RadarEvent]?
) -> Void
typealias RadarContextAPICompletionHandler = (
    _ status: RadarStatus, _ res: [AnyHashable: Any]?, _ context: RadarContext?
) -> Void
typealias RadarSearchPlacesAPICompletionHandler = (
    _ status: RadarStatus, _ res: [AnyHashable: Any]?, _ places: [RadarPlace]?
) -> Void
typealias RadarSearchGeofencesAPICompletionHandler = (
    _ status: RadarStatus, _ res: [AnyHashable: Any]?, _ geofences: [RadarGeofence]?
) -> Void
typealias RadarSearchBeaconsAPICompletionHandler = (
    _ status: RadarStatus, _ res: [AnyHashable: Any]?, _ beacons: [RadarBeacon]?, _ beaconUUIDs: [String]?
) -> Void
typealias RadarGeocodeAPICompletionHandler = (
    _ status: RadarStatus, _ res: [AnyHashable: Any]?, _ addresses: [RadarAddress]?
) -> Void
typealias RadarIPGeocodeAPICompletionHandler = (
    _ status: RadarStatus, _ res: [AnyHashable: Any]?, _ address: RadarAddress?, _ proxy: Bool, _ error: Error?
) -> Void
typealias RadarDistanceAPICompletionHandler = (
    _ status: RadarStatus, _ res: [AnyHashable: Any]?, _ routes: RadarRoutes?
) -> Void
typealias RadarMatrixAPICompletionHandler = (
    _ status: RadarStatus, _ res: [AnyHashable: Any]?, _ matrix: RadarRouteMatrix?
) -> Void
typealias RadarConfigAPICompletionHandler = (_ status: RadarStatus, _ config: RadarConfig?) -> Void
typealias RadarSendEventAPICompletionHandler = (
    _ status: RadarStatus, _ res: [AnyHashable: Any]?, _ event: RadarEvent?
) -> Void

// Objective-C callers see this class through `RadarAPIClient+Internal.h`. Keep the two in sync.
/// Sends the SDK's requests to the Radar API.
///
/// The callback requests keep the behavior of the Objective-C client they replace: they complete synchronously when
/// they fail before sending, and otherwise on the main thread, where `apiHelper` calls back. The `async` requests send
/// through `asyncAPIHelper`.
@objc(RadarAPIClient)
final class RadarAPIClient: NSObject, @unchecked Sendable {

    struct APIError: Error {
        let data: Data
        let response: URLResponse
        let message: String
    }

    @objc(sharedInstance)
    static let shared = RadarAPIClient()

    // Sends the callback requests. Tests replace it with a mock.
    var apiHelper: APIRequesting
    // Track replay uploads many locations in one request, so it gets a helper with a longer timeout.
    var replayApiHelper: APIRequesting = RadarAPIHelper.extendedTimeout()
    // Where requests read location permissions. Tests replace it, so building a request never waits on locationd.
    var permissionsHelper: RadarPermissionsHelping = RadarPermissionsHelperSwift()
    // Tests replace it with a queue that has no cooldown.
    var trackQueue = RadarTrackQueue()
    let asyncAPIHelper: RadarAPIHelper

    /// `apiHelper` sends both the callback and the `async` requests. Without it, each kind keeps the session it used
    /// before the migration to Swift.
    init(apiHelper: RadarAPIHelper? = nil) {
        asyncAPIHelper = apiHelper ?? RadarAPIHelper()
        self.apiHelper = apiHelper ?? RadarAPIHelper(standardSession: nil)
        super.init()
    }

    /// The Objective-C classes the client uses. `+[RadarSwiftBridge load]` sets it before `main`.
    static var objc: RadarAPIClientObjCProtocol? { RadarSwift.apiClientObjC }

    static func headers(publishableKey: String) -> [String: String] {
        let appInfoJSON = RadarUtils.escapeNonAsciiCharacters(RadarUtils.dictionaryToJson(RadarUtils.appInfo))
        var headers = [
            "Authorization": publishableKey,
            "Content-Type": "application/json",
            "X-Radar-Config": "true",
            "X-Radar-Device-Make": RadarUtils.deviceMake,
            "X-Radar-Device-Model": RadarUtils.deviceModel,
            // The OS version.
            "X-Radar-Device-OS": objc?.deviceOS() ?? RadarUtils.deviceOSVersion,
            "X-Radar-Device-Type": RadarUtils.deviceType,
            "X-Radar-SDK-Version": RadarUtils.sdkVersion,
            "X-Radar-Network-Type": RadarUtils.networkType.rawValue,
            "X-Radar-App-Info": appInfoJSON,
        ]
        headers["X-Radar-Mobile-Origin"] = Bundle.main.bundleIdentifier
        if RadarSettings.xPlatform {
            headers["X-Radar-X-Platform-SDK-Type"] = RadarSettings.xPlatformSDKType
            headers["X-Radar-X-Platform-SDK-Version"] = RadarSettings.xPlatformSDKVersion
        } else {
            headers["X-Radar-X-Platform-SDK-Type"] = RadarUtils.nativeXPlatformSDKType
        }
        headers["X-Radar-Product"] = RadarSettings.product
        return headers
    }

    /// Percent-encodes `url` with the characters a query allows, as the Objective-C client did for most requests.
    static func encodedURL(_ url: String) -> String {
        url.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? url
    }

    /// `value` as Objective-C's `%@` formats it, so query strings stay the same: a nil value is "(null)".
    static func formatted(_ value: Any?) -> String {
        value.map { "\($0)" } ?? "(null)"
    }

    /// Applies `tracingEnabled` from `meta.<settingsKey>` in a successful response. `sessionId` must be the session
    /// sent with the request, not the current one. A missing or non-boolean value means not sampled. When `traceSpan`
    /// is set, a sampled decision's flush waits until it ends, so the upload includes the request's trace.
    func applySamplingDecision(
        sessionId: String,
        response res: [AnyHashable: Any],
        settingsKey: String,
        traceSpan: RadarTraceSpan?
    ) {
        let meta = res["meta"] as? [AnyHashable: Any]
        let settings = meta?[settingsKey] as? [AnyHashable: Any]
        let sampled = (settings?["tracingEnabled"] as? NSNumber)?.boolValue ?? false
        RadarTraceManager.shared.onSamplingDecision(sessionId: sessionId, sampled: sampled, flushAfter: traceSpan)
    }

    func assertResponseCode(_ code: Int, data: Data) throws {
        if let error = RadarAPIHelper.responseError(code, data: data) {
            throw error
        }
    }

    // MARK: - Assets, logs, and traces

    func getAsset(url: String) async throws -> Data {
        let (data, _) =
            if url.starts(with: "http") {
                try await asyncAPIHelper.request(method: "GET", url: url)
            } else {
                try await asyncAPIHelper.radarRequest(method: "GET", url: "assets/\(url)")
            }
        return data
    }

    func sendLogs(logs: [RadarLog]) async throws {
        let body: [String: Any?] = [
            "id": RadarSettings.id ?? "",
            "installId": RadarSettings.installId,
            "deviceId": await RadarUtils.deviceId,
            "sessionId": RadarSettings.sessionId,
            "logs": logs.map(\.dict),
        ]

        let (_, response) = try await asyncAPIHelper.radarRequest(method: "POST", url: "logs", body: body)

        if response.statusCode >= 200 && response.statusCode < 300 {
            return
        } else {
            throw RadarError(status: .errorServer, message: "Failed to send logs")
        }
    }

    /// Uploads an OTLP/JSON trace batch to `/v1/traces`, authenticated with `publishableKey` so the key that selected
    /// the batch also uploads it. Returns the raw response; `RadarTraceManager` decides what to do with the batch.
    /// Throws on network errors.
    func postTraces(body: Data, publishableKey: String) async throws -> (Data, HTTPURLResponse) {
        return try await asyncAPIHelper.radarRequest(
            host: .defaultHost,
            method: "POST",
            url: "traces",
            body: body,
            publishableKey: publishableKey
        )
    }

    // MARK: - Geofence sync and reveal risk

    func fetchSyncRegion(latitude: Double, longitude: Double) async throws -> SyncRegionResponse {
        var body: [String: Any?] = [
            "latitude": latitude,
            "longitude": longitude,
        ]

        if let userId = RadarSettings.userId {
            body["userId"] = userId
        }

        let (data, _) = try await asyncAPIHelper.radarRequest(
            method: "POST",
            url: "sync/region",
            body: body
        )

        guard let res = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw URLError(.cannotParseResponse)
        }

        let decoder = JSONDecoder()

        var geofences: [RadarGeofenceSwift]?
        if let arr = res["geofences"] as? [[String: Any]],
            let jsonData = try? JSONSerialization.data(withJSONObject: arr)
        {
            geofences = try? decoder.decode([RadarGeofenceSwift].self, from: jsonData)
        }

        var places: [RadarPlaceSwift]?
        if let arr = res["places"] as? [[String: Any]],
            let jsonData = try? JSONSerialization.data(withJSONObject: arr)
        {
            places = try? decoder.decode([RadarPlaceSwift].self, from: jsonData)
        }

        var beacons: [RadarBeaconSwift]?
        if let arr = res["beacons"] as? [[String: Any]],
            let jsonData = try? JSONSerialization.data(withJSONObject: arr)
        {
            beacons = try? decoder.decode([RadarBeaconSwift].self, from: jsonData)
        }

        var regionCenter: RadarCoordinate?
        var regionRadius: Double?
        if let regionDict = res["region"] as? [String: Any],
            let lat = regionDict["latitude"] as? Double,
            let lng = regionDict["longitude"] as? Double,
            let radius = regionDict["radius"] as? Double,
            radius > 0
        {
            regionCenter = RadarCoordinate(latitude: lat, longitude: lng)
            regionRadius = radius
        }

        return SyncRegionResponse(
            geofences: geofences,
            places: places,
            beacons: beacons,
            regionCenter: regionCenter,
            regionRadius: regionRadius
        )
    }

    func revealRisk(
        preparedPayload: RadarPreparedFraudPayload,
        useSecondaryVerifiedHost: Bool
    ) async throws -> RadarRevealRiskToken {
        let installId = RadarSettings.installId

        let params: [String: Any?] = [
            "installId": installId,
            "userId": RadarSettings.userId,
            "deviceId": await RadarUtils.deviceId,
            "description": RadarSettings.description,
            "metadata": RadarSettings.metadata,
            "sessionId": RadarSettings.sessionId,
            "deviceType": RadarUtils.deviceType,
            "deviceMake": RadarUtils.deviceMake,
            "sdkVersion": RadarUtils.sdkVersion,
            "deviceModel": RadarUtils.deviceModel,
            "deviceOS": RadarUtils.deviceOSVersion,
            "country": RadarUtils.country,
            "timeZoneOffset": RadarUtils.timeZoneOffset,
            "lang": RadarSettings.userLanguage,
            "appId": Bundle.main.bundleIdentifier,
            "appName": Bundle.main.object(forInfoDictionaryKey: "CFBundleName"),
            "appVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString"),
            "appBuild": Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion"),
            "xPlatformType": RadarSettings.xPlatform ? RadarSettings.xPlatformSDKType : RadarUtils.nativeXPlatformSDKType,
            "xPlatformSDKVersion": RadarSettings.xPlatform ? RadarSettings.xPlatformSDKVersion : nil,
        ]

        let (data, response) = try await asyncAPIHelper.radarRequest(
            host: useSecondaryVerifiedHost ? .verifiedSecondaryHost : .verifiedHost,
            method: "POST",
            url: "reveal/risk",
            body: params,
            prepareRequest: { request in
                try preparedPayload.prepareRequest(request)
            }
        )

        try assertResponseCode(response.statusCode, data: data)

        guard let result = RadarRevealRiskToken.fromData(data) else {
            throw APIError(data: data, response: response, message: "Failed to parse reveal risk response")
        }
        return result
    }
}
