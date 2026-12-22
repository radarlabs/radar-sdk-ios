//
//  RadarTrackRequestBuilder.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import Foundation

/// The body of a `/v1/track` request, and the values the client needs again when it handles the response.
struct RadarTrackRequest {
    var params: [String: Any]
    /// The session sent with the request. Nil for an anonymous track, which sends no session, so its response has no
    /// sampling decision.
    let sessionId: String?
    let options: RadarTrackingOptions
    /// The motion, pressure, and indoor fields, which the client also writes to the user in the response.
    let locationMetadata: [String: Any]
    let anonymous: Bool
    let location: CLLocation?
    let source: RadarLocationSource
    let stopped: Bool
    let verifiedContext: RadarVerifiedContext?
    /// The registered notifications not delivered yet. The client saves them when the track fails on the server.
    var notificationsRemaining: [Any] = []
}

/// Builds the body of a `/v1/track` request from the SDK's settings and state. It's separate from the client so tests
/// can check a body without sending it.
struct RadarTrackRequestBuilder {
    /// Nil only for an IP-only verified check.
    let location: CLLocation?
    let stopped: Bool
    let foreground: Bool
    let source: RadarLocationSource
    let replayed: Bool
    let beacons: [RadarBeacon]?
    let indoorLocation: CLLocation?
    /// A verified track when set, and a track that is not verified when nil.
    let verifiedContext: RadarVerifiedContext?
    let permissionsHelper: RadarPermissionsHelping

    func build() -> RadarTrackRequest {  // swiftlint:disable:this function_body_length
        var params: [String: Any] = [:]
        let anonymous = RadarSettings.anonymousTrackingEnabled
        params["anonymous"] = anonymous
        var sessionId: String?
        if anonymous {
            params["deviceId"] = "anonymous"
            params["geofenceIds"] = RadarState.shared.geofenceIds
            params["placeId"] = RadarState.shared.placeId
            params["regionIds"] = RadarState.shared.regionIds
            params["beaconIds"] = RadarState.shared.beaconIds
        } else {
            params["id"] = RadarSettings.id
            params["installId"] = RadarSettings.installId
            params["userId"] = RadarSettings.userId
            params["deviceId"] = RadarAPIClient.objc?.deviceId()
            params["description"] = RadarSettings.description
            params["metadata"] = RadarSettings.metadata
            let userTags = RadarSettings.tags
            if !userTags.isEmpty {
                params["userTags"] = userTags
            }
            sessionId = RadarSettings.sessionId
            params["sessionId"] = sessionId
        }
        // The server runs an IP-only check only when the request has no location and asks for it with
        // verificationLevel "ip". A request with a location is always a precise check.
        if let location {
            addLocationParams(to: &params, location: location)
        } else {
            params["verificationLevel"] = "ip"
        }
        params["foreground"] = foreground
        params["stopped"] = stopped
        params["replayed"] = replayed
        Self.addDeviceParams(to: &params, source: source)
        params["pushNotificationToken"] = RadarSettings.pushNotificationToken
        params["locationExtensionToken"] = RadarSettings.locationExtensionToken

        // An IP-only check has no location, so the server does not use trips for it.
        if location != nil, let tripOptions = Radar.getTripOptions() {
            params["tripOptions"] = Self.tripParams(tripOptions)
        }
        let options = Radar.getTrackingOptions()
        if location != nil && options.syncGeofences {
            params["nearbyGeofences"] = true
        }
        if let beacons {
            params["beacons"] = RadarBeacon.array(for: beacons)
        }
        params["locationAuthorization"] = RadarUtils.locationAuthorization(
            for: permissionsHelper.currentLocationAuthorizationStatus())
        params["locationAccuracyAuthorization"] = RadarUtils.locationAccuracyAuthorization(
            for: permissionsHelper.locationAccuracyAuthorization())
        params["notificationAuthorization"] = RadarState.shared.notificationPermissionGranted
        params["bluetoothAuthorization"] = permissionsHelper.bluetoothAuthorization
        params["trackingOptions"] = options.dictionaryValue()

        params["usingRemoteTrackingOptions"] = RadarSettings.tracking && RadarSettings.remoteTrackingOptions != nil

        params["verified"] = verifiedContext != nil
        if let verifiedContext {
            Self.addVerifiedParams(to: &params, verifiedContext: verifiedContext)
        }

        params["appId"] = Bundle.main.bundleIdentifier
        params["appName"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleName")
        params["appVersion"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString")
        params["appBuild"] = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion")

        var locationMetadata: [String: Any] = [:]
        if let location {
            addLocationMetadata(to: &locationMetadata, params: &params, location: location, options: options)
        }
        if !locationMetadata.isEmpty {
            params["locationMetadata"] = locationMetadata
        }

        // The altitude adjustments from earlier track responses.
        if let altitudeAdjustments = RadarState.shared.altitudeAdjustments, !altitudeAdjustments.isEmpty {
            params["altitudeAdjustments"] = altitudeAdjustments
        }

        return RadarTrackRequest(
            params: params, sessionId: sessionId, options: options, locationMetadata: locationMetadata,
            anonymous: anonymous, location: location, source: source, stopped: stopped, verifiedContext: verifiedContext)
    }

    /// Writes the device, app platform, and source fields of a track request.
    private static func addDeviceParams(to params: inout [String: Any], source: RadarLocationSource) {
        params["deviceType"] = RadarUtils.deviceType
        params["deviceMake"] = RadarUtils.deviceMake
        params["sdkVersion"] = RadarUtils.sdkVersion
        params["deviceModel"] = RadarUtils.deviceModel
        // The OS version.
        params["deviceOS"] = RadarAPIClient.objc?.deviceOS()
        // Read each time, so a change to the locale or time zone shows in the next track.
        params["country"] = (Locale.current as NSLocale).object(forKey: .countryCode)
        params["timeZoneOffset"] = NSNumber(value: Int32(NSTimeZone.local.secondsFromGMT()))
        params["source"] = Radar.stringForLocationSource(source)
        params["lang"] = RadarSettings.userLanguage
        if RadarSettings.xPlatform {
            params["xPlatformType"] = RadarSettings.xPlatformSDKType
            params["xPlatformSDKVersion"] = RadarSettings.xPlatformSDKVersion
        } else {
            params["xPlatformType"] = RadarUtils.nativeXPlatformSDKType
        }
    }

    private static func tripParams(_ tripOptions: RadarTripOptions) -> [String: Any] {
        var tripParams: [String: Any] = ["version": "2"]
        if !tripOptions.externalId.isEmpty {
            tripParams["externalId"] = tripOptions.externalId
        }
        tripParams["metadata"] = tripOptions.metadata
        tripParams["destinationGeofenceTag"] = tripOptions.destinationGeofenceTag
        tripParams["destinationGeofenceExternalId"] = tripOptions.destinationGeofenceExternalId
        tripParams["mode"] = Radar.stringForMode(tripOptions.mode)
        return tripParams
    }

    /// Writes the verified fields of a track request.
    private static func addVerifiedParams(to params: inout [String: Any], verifiedContext: RadarVerifiedContext) {
        params["expectedCountryCode"] = verifiedContext.expectedCountryCode
        params["expectedStateCode"] = verifiedContext.expectedStateCode
        params["expectedAddress"] = verifiedContext.expectedAddress
        params["reason"] = verifiedContext.reason
        params["transactionId"] = verifiedContext.transactionId
        params["revealRiskId"] = verifiedContext.revealRiskId
        // The IP-only check that asked for this precise check (step-up). The server has not confirmed the name yet.
        params["previousCheckId"] = verifiedContext.previousCheckId
    }

    /// Writes the device location fields of a track request. An IP-only request has none of them.
    private func addLocationParams(to params: inout [String: Any], location: CLLocation) {
        params["latitude"] = location.coordinate.latitude
        params["longitude"] = location.coordinate.longitude
        let accuracy: CLLocationAccuracy = location.horizontalAccuracy <= 0 ? 1 : location.horizontalAccuracy
        params["accuracy"] = accuracy
        params["altitude"] = location.altitude
        params["verticalAccuracy"] = location.verticalAccuracy
        params["speed"] = location.speed
        params["speedAccuracy"] = location.speedAccuracy
        params["course"] = location.course
        params["courseAccuracy"] = location.courseAccuracy
        if let floor = location.floor {
            params["floorLevel"] = floor.level
        }
        let nowMs = Int(Date().timeIntervalSince1970 * 1000)
        let locationMs = Int(location.timestamp.timeIntervalSince1970 * 1000)
        if RadarSettings.sdkConfiguration?.useForegroundLocationUpdatedAtMsDiff == true || !foreground {
            params["updatedAtMsDiff"] = nowMs - locationMs
        }
        params["locationMs"] = locationMs
    }

    /// Writes the motion, pressure, and indoor fields that come from the device location.
    private func addLocationMetadata(
        to locationMetadata: inout [String: Any],
        params: inout [String: Any],
        location: CLLocation,
        options: RadarTrackingOptions
    ) {
        if options.useMotion {
            locationMetadata["motionActivityData"] = RadarState.shared.lastMotionActivityData
            locationMetadata["heading"] = RadarState.shared.lastHeadingData
            locationMetadata["speed"] = location.speed
            locationMetadata["speedAccuracy"] = location.speedAccuracy
            locationMetadata["course"] = location.course
            locationMetadata["courseAccuracy"] = location.courseAccuracy
            locationMetadata["battery"] = RadarAPIClient.objc?.batteryLevel()
            locationMetadata["altitude"] = location.altitude
            locationMetadata["ellipsoidalAltitude"] = location.ellipsoidalAltitude
            locationMetadata["isProducedByAccessory"] = location.sourceInformation?.isProducedByAccessory ?? false
            locationMetadata["isSimulatedBySoftware"] = location.sourceInformation?.isSimulatedBySoftware ?? false
        }

        if options.usePressure {
            locationMetadata["altitude"] = location.altitude
            locationMetadata["floor"] = location.floor?.level ?? 0
            let pressureData = RadarState.shared.lastRelativeAltitudeData
            locationMetadata["pressureHPa"] = pressureData
            if let motionAuth = RadarState.shared.motionAuthorizationString {
                params["motionAuthorization"] = motionAuth
            }
            if let pressureData {
                let pressure = RadarAPIClient.formatted(pressureData["pressure"])
                let relativeAltitude = RadarAPIClient.formatted(pressureData["relativeAltitude"])
                RadarLogger.shared.log(
                    level: .debug,
                    message: "Including pressure metadata: pressure=\(pressure) hPa, relative=\(relativeAltitude) m")
            } else {
                RadarLogger.shared.log(
                    level: .warning,
                    message: "usePressure enabled but no recent pressure data available; sending without pressureHPa")
            }
        }

        // RadarIndoors.getLocation only returns a location with a usable (valid, non-origin) coordinate, so the nil
        // check alone is enough here.
        if options.useIndoorScan, let indoorLocation {
            locationMetadata["indoorMLLatitude"] = indoorLocation.coordinate.latitude
            locationMetadata["indoorMLLongitude"] = indoorLocation.coordinate.longitude
            locationMetadata["deviceLatitude"] = params["latitude"]
            locationMetadata["deviceLongitude"] = params["longitude"]
            // CRITICAL: Overwrite the reported coordinates with the indoor ML model's prediction.
            params["latitude"] = indoorLocation.coordinate.latitude
            params["longitude"] = indoorLocation.coordinate.longitude
        }
    }
}
