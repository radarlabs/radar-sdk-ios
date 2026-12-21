//
//  RadarAPIClient+TrackResponse.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import Foundation

// Handles the response to a track request: updates the SDK's state and tells the delegate.
extension RadarAPIClient {

    func handleTrackResponse(
        status: RadarStatus,
        res: [AnyHashable: Any]?,
        request: RadarTrackRequest,
        traceSpan: RadarTraceSpan?,
        completionHandler: @escaping RadarTrackAPICompletionHandler
    ) {
        let location = request.location
        let verified = request.verifiedContext != nil

        guard status == .success, let res else {
            handleTrackFailure(
                status: status, request: request, completionHandler: completionHandler)
            return
        }

        // An IP-only check sends no location, so it does not reset the stop to replay or the time of the last
        // location sync.
        if location != nil {
            RadarState.shared.lastFailedStoppedLocation = nil
        }
        Self.objc?.flushLogs()
        if let sessionId = request.sessionId {
            applySamplingDecision(sessionId: sessionId, response: res, settingsKey: "featureSettings", traceSpan: traceSpan)
        }
        RadarTraceManager.shared.flush(after: traceSpan)
        if location != nil {
            RadarSettings.updateLastTrackedTime()
        }

        let config = RadarConfig.from(dictionary: res as? [String: Any])
        let requestedVerificationLevel: RadarVerificationLevel = location != nil ? .precise : .ip

        let handled = RadarTrackResponseHandler.handleResponse(
            res, verified: verified, requestedVerificationLevel: requestedVerificationLevel
        ) { responseStatus, response, token in
            guard responseStatus == .success else {
                Self.failTrack(responseStatus, completionHandler: completionHandler)
                return
            }

            RadarOfflineEventManager.reset()
            Self.objc?.delegateDidUpdateToken(token)
            completionHandler(.success, response, nil, nil, nil, config, token)
        }
        if handled {
            return
        }

        guard let location else {
            // The handler above returned for every verified format except JWS, and only a verified request can omit
            // the location, so this is a JWS response to an IP check.
            Self.handleIPJWSResponse(res, config: config, completionHandler: completionHandler)
            return
        }

        Self.handleLocationResponse(
            res, location: location, request: request, config: config, completionHandler: completionHandler)
    }

    private static func handleLocationResponse(
        _ res: [AnyHashable: Any],
        location: CLLocation,
        request: RadarTrackRequest,
        config: RadarConfig?,
        completionHandler: @escaping RadarTrackAPICompletionHandler
    ) {
        var userObj = res["user"]
        if var userDict = userObj as? [AnyHashable: Any] {
            userDict["metadata"] = request.locationMetadata
            userObj = userDict

            // Stores the altitude adjustments from the user, for the next track request.
            if let altitudeAdjustments = userDict["altitudeAdjustments"] as? [[String: Any]] {
                RadarState.shared.altitudeAdjustments = altitudeAdjustments
                RadarLogger.shared.log(
                    level: .debug,
                    message: "Stored \(altitudeAdjustments.count) altitude adjustments from track response")
            } else {
                RadarState.shared.altitudeAdjustments = nil
            }
        }
        let events = RadarEvent.events(from: res["events"])
        let user = userObj.flatMap { RadarUser(object: $0) }
        let nearbyGeofences = Self.objc?.geofences(fromObject: res["nearbyGeofences"])
        let token = RadarVerifiedLocationToken(object: res)

        // Called on every track, with no messages when the response has none, as the Objective-C client did.
        nonisolated(unsafe) let inAppMessages = RadarInAppMessage_Swift.fromArray(res["inAppMessages"] as Any)
        // The helper calls back on the main thread.
        MainActor.assumeIsolated {
            RadarInAppMessageManager.shared.onInAppMessageReceived(messages: inAppMessages)
        }

        if let user {
            Self.updateState(user: user)
        }

        RadarOfflineEventManager.reset()

        if let events, let user {
            RadarSettings.id = user._id
            RadarState.shared.radarUser = user

            updateTrip(from: user)
            RadarSettings.userDebug = user.debug

            Self.objc?.delegateDidUpdateLocation(location, user: user)

            if !events.isEmpty {
                Self.objc?.delegateDidReceiveEvents(events, user: user)
            }

            if let token {
                Self.objc?.delegateDidUpdateToken(token)
            }

            if let regions = res["nearbyBeaconRegions"] as? [[String: Any]] {
                nonisolated(unsafe) let beaconRegions = regions
                MainActor.assumeIsolated {
                    RadarOneShotBeaconManager.shared.registerBeaconRegionNotifications(from: beaconRegions)
                }
            }

            return completionHandler(.success, res, events, user, nearbyGeofences, config, token)
        }

        RadarLogger.shared.log(
            level: .info, message: "Setting \(request.notificationsRemaining.count) notifications remaining")
        RadarState.shared.registeredNotificationDictionaries = request.notificationsRemaining as? [[String: Any]]

        Self.failTrack(.errorServer, completionHandler: completionHandler)
    }

    private static func updateTrip(from user: RadarUser) {
        if let trip = user.trip {
            // The server's trip has the latest ETAs and leg statuses.
            RadarSettings.trip = trip
        } else if RadarSettings.tripOptions != nil {
            // The trip ended on the server, so restore the tracking options from before it.
            Self.objc?.restartPreviousTrackingOptions()
            RadarSettings.tripOptions = nil
            RadarSettings.trip = nil
        }
    }

    private func handleTrackFailure(
        status: RadarStatus,
        request: RadarTrackRequest,
        completionHandler: @escaping RadarTrackAPICompletionHandler
    ) {
        guard let location = request.location else {
            // An IP-only check has no location to replay or to generate offline events from.
            Self.failTrack(status, completionHandler: completionHandler)
            return
        }

        let source = request.source
        if request.options.replay == .all {
            // The buffer gets a copy of the params, marked as replayed.
            var bufferParams = request.params
            if request.verifiedContext != nil {
                // Replays must not persist an envelope tied to this request.
                bufferParams.removeValue(forKey: "fraudPayload")
            }
            bufferParams["replayed"] = true

            // Skip notification removal under XCTest. RadarNotificationHelper_Swift.shared resolves its notification
            // center from UNUserNotificationCenter.current(), which has no app bundle or notification entitlements in
            // the unit-test host and misbehaves there. This matches the XCTestCase guards elsewhere in the SDK.
            // TODO: route through the injectable NotificationCenterProtocol seam instead so tests can use a mock and
            // this guard can be deleted.
            if NSClassFromString("XCTestCase") == nil {
                // Removal reads only each notification's identifier.
                let notifications = (request.params["notificationDiff"] as? [[String: Any]])?.map { notification in
                    notification.compactMapValues { $0 as? String } as [String: Sendable]
                }
                Task {
                    await RadarNotificationHelper.shared.removeRegisteredNotifications(notifications: notifications)
                }
            }

            RadarReplayBuffer.sharedInstance.writeNewReplayToBuffer(bufferParams)
        } else if request.options.replay == .stops && request.stopped
            && !(source == .foregroundLocation || source == .manualLocation)
        {
            RadarState.shared.lastFailedStoppedLocation = location
        }

        Self.objc?.delegateDidFail(status: status)

        // Generates offline events on track failure, when offlineEventGenerationEnabled is on.
        RadarOfflineEventManager.handleTrackFailure(location)

        completionHandler(status, nil, nil, nil, nil, Self.offlineConfigAfterTrackFailure(at: location), nil)
    }

    /// Saves the user's geofences, place, regions, and beacons, which the next anonymous track sends.
    private static func updateState(user: RadarUser) {
        let inGeofences = !(user.geofences?.isEmpty ?? true)
        let atPlace = user.place != nil
        RadarState.shared.canExit = inGeofences || atPlace

        RadarState.shared.geofenceIds = (user.geofences ?? []).map(\._id)
        RadarState.shared.placeId = user.place?._id
        RadarState.shared.regionIds = [user.country, user.state, user.dma, user.postalCode].compactMap { $0?._id }
        // shortcut: a beacon without an _id is skipped. The Objective-C client threw an exception on one.
        RadarState.shared.beaconIds = (user.beacons ?? []).compactMap(\._id)
    }

    /// The tracking options from the offline location after a failed track, or nil. Only with useOfflineRTOUpdates.
    static func offlineConfigAfterTrackFailure(at location: CLLocation?) -> RadarConfig? {
        guard RadarSettings.sdkConfiguration?.useOfflineRTOUpdates == true,
            let location,
            let offlineOptions = RadarOfflineEventManager.updateTrackingOptions(for: location)
        else {
            return nil
        }
        return RadarConfig.from(dictionary: ["meta": ["trackingOptions": offlineOptions.dictionaryValue()]])
    }

    /// Sends `status` to the delegate as a failure, then completes the track request with it.
    static func failTrack(_ status: RadarStatus, completionHandler: RadarTrackAPICompletionHandler) {
        objc?.delegateDidFail(status: status)
        completionHandler(status, nil, nil, nil, nil, nil, nil)
    }

    /// A JWS response to an IP-only check: delivers the token and the events, but does not change location,
    /// geofence, place, region, beacon, or trip state.
    private static func handleIPJWSResponse(
        _ res: [AnyHashable: Any],
        config: RadarConfig?,
        completionHandler: RadarTrackAPICompletionHandler
    ) {
        let events = RadarEvent.events(from: res["events"])
        let token = RadarVerifiedLocationToken(object: res, requestedVerificationLevel: .ip)
        guard let events, let token else {
            failTrack(.errorServer, completionHandler: completionHandler)
            return
        }
        // The user is optional: it is nil when the response user has no location.
        let user = token.user

        if !events.isEmpty {
            objc?.delegateDidReceiveEvents(events, user: user)
        }
        objc?.delegateDidUpdateToken(token)
        completionHandler(.success, res, events, user, nil, config, token)
    }
}
