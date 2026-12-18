//
//  RadarAPIClient+Track.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import Foundation

extension RadarAPIClient {

    // MARK: - Track

    @objc(trackWithLocation:stopped:foreground:source:replayed:beacons:indoorLocation:completionHandler:)
    func track(  // swiftlint:disable:this function_parameter_count
        with location: CLLocation,
        stopped: Bool,
        foreground: Bool,
        source: RadarLocationSource,
        replayed: Bool,
        beacons: [RadarBeacon]?,
        indoorLocation: CLLocation?,
        completionHandler: @escaping RadarTrackAPICompletionHandler
    ) {
        track(
            with: location, stopped: stopped, foreground: foreground, source: source, replayed: replayed,
            beacons: beacons, indoorLocation: indoorLocation, verifiedContext: nil, traceSpan: nil,
            completionHandler: completionHandler)
    }

    @objc(trackWithLocation:stopped:foreground:source:replayed:beacons:indoorLocation:traceSpan:completionHandler:)
    func track(  // swiftlint:disable:this function_parameter_count
        with location: CLLocation,
        stopped: Bool,
        foreground: Bool,
        source: RadarLocationSource,
        replayed: Bool,
        beacons: [RadarBeacon]?,
        indoorLocation: CLLocation?,
        traceSpan: RadarTraceSpan?,
        completionHandler: @escaping RadarTrackAPICompletionHandler
    ) {
        track(
            with: location, stopped: stopped, foreground: foreground, source: source, replayed: replayed,
            beacons: beacons, indoorLocation: indoorLocation, verifiedContext: nil, traceSpan: traceSpan,
            completionHandler: completionHandler)
    }

    /// Sends a verified track when `verifiedContext` is not nil.
    @objc(trackWithLocation:stopped:foreground:source:replayed:beacons:indoorLocation:verifiedContext:completionHandler:)
    func track(  // swiftlint:disable:this function_parameter_count
        with location: CLLocation,
        stopped: Bool,
        foreground: Bool,
        source: RadarLocationSource,
        replayed: Bool,
        beacons: [RadarBeacon]?,
        indoorLocation: CLLocation?,
        verifiedContext: RadarVerifiedContext?,
        completionHandler: @escaping RadarTrackAPICompletionHandler
    ) {
        track(
            with: location, stopped: stopped, foreground: foreground, source: source, replayed: replayed,
            beacons: beacons, indoorLocation: indoorLocation, verifiedContext: verifiedContext, traceSpan: nil,
            completionHandler: completionHandler)
    }

    /// Sends a verified track when `verifiedContext` is not nil. Creates the request's client span as a child of
    /// `traceSpan`, on the branch the track takes. A nil `traceSpan` means the call isn't traced.
    @objc(trackWithLocation:stopped:foreground:source:replayed:beacons:indoorLocation:verifiedContext:traceSpan:completionHandler:)
    func track(  // swiftlint:disable:this function_parameter_count
        with location: CLLocation,
        stopped: Bool,
        foreground: Bool,
        source: RadarLocationSource,
        replayed: Bool,
        beacons: [RadarBeacon]?,
        indoorLocation: CLLocation?,
        verifiedContext: RadarVerifiedContext?,
        traceSpan: RadarTraceSpan?,
        completionHandler: @escaping RadarTrackAPICompletionHandler
    ) {
        sendTrack(
            RadarTrackRequestBuilder(
                location: location, stopped: stopped, foreground: foreground, source: source, replayed: replayed,
                beacons: beacons, indoorLocation: indoorLocation, verifiedContext: verifiedContext,
                permissionsHelper: permissionsHelper),
            traceSpan: traceSpan,
            completionHandler: completionHandler)
    }

    /// Sends an IP-only verified check: the request has no device location, and the response does not change
    /// location, geofence, place, region, beacon, or trip state.
    @objc(trackIPWithStopped:foreground:verifiedContext:completionHandler:)
    func trackIP(
        withStopped stopped: Bool,
        foreground: Bool,
        verifiedContext: RadarVerifiedContext,
        completionHandler: @escaping RadarTrackAPICompletionHandler
    ) {
        trackIP(
            withStopped: stopped, foreground: foreground, verifiedContext: verifiedContext, traceSpan: nil,
            completionHandler: completionHandler)
    }

    @objc(trackIPWithStopped:foreground:verifiedContext:traceSpan:completionHandler:)
    func trackIP(
        withStopped stopped: Bool,
        foreground: Bool,
        verifiedContext: RadarVerifiedContext,
        traceSpan: RadarTraceSpan?,
        completionHandler: @escaping RadarTrackAPICompletionHandler
    ) {
        // A foreground source also keeps the request out of the track batch.
        sendTrack(
            RadarTrackRequestBuilder(
                location: nil, stopped: stopped, foreground: foreground, source: .foregroundLocation, replayed: false,
                beacons: nil, indoorLocation: nil, verifiedContext: verifiedContext,
                permissionsHelper: permissionsHelper),
            traceSpan: traceSpan,
            completionHandler: completionHandler)
    }

    private func sendTrack(
        _ builder: RadarTrackRequestBuilder,
        traceSpan: RadarTraceSpan?,
        completionHandler: @escaping RadarTrackAPICompletionHandler
    ) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil, nil, nil, nil, nil, nil)
        }
        // The notification diff can call back on any thread. The Objective-C client sent the track from there too.
        nonisolated(unsafe) let builtRequest = builder.build()
        nonisolated(unsafe) let completionHandler = completionHandler
        nonisolated(unsafe) let builder = builder

        if builtRequest.anonymous {
            RadarAPIClient.shared.getConfigForUsage("track", verified: builder.verifiedContext != nil) { _, _ in }
        }

        RadarNotificationUtils.getNotificationDiff { notificationsDelivered, notificationsRemaining in
            var request = builtRequest
            request.params["notificationDiff"] = notificationsDelivered
            request.notificationsRemaining = notificationsRemaining

            RadarAPIClient.shared.makeTrackRequest(
                request,
                builder: builder,
                publishableKey: publishableKey,
                traceSpan: traceSpan,
                completionHandler: completionHandler)
        }
    }

    private func makeTrackRequest(  // swiftlint:disable:this function_body_length
        _ request: RadarTrackRequest,
        builder: RadarTrackRequestBuilder,
        publishableKey: String,
        traceSpan: RadarTraceSpan?,
        completionHandler: @escaping RadarTrackAPICompletionHandler
    ) {
        let params = request.params
        let options = request.options
        let location = builder.location
        let source = builder.source
        let verified = builder.verifiedContext != nil
        let preparedFraudPayload = builder.verifiedContext?.preparedFraudPayload
        let batchingEnabled = options.batchSize > 0 || options.batchInterval > 0

        if batchingEnabled && source != .manualLocation && source != .foregroundLocation {
            let buffer = RadarReplayBuffer.sharedInstance
            buffer.addToBatch(params, options: options)

            if buffer.shouldFlushBatch(withOptions: options) {
                RadarLogger.shared.log(level: .debug, message: "Flushing batch: size limit reached")
                buffer.flushBatch()
            }

            RadarSettings.updateLastTrackedTime()
            traceSpan?.markBatched()
            completionHandler(.success, nil, nil, nil, nil, nil, nil)
            return
        }

        let host = Self.host(
            verified: verified, useSecondaryVerifiedHost: builder.verifiedContext?.useSecondaryVerifiedHost ?? false)
        let url = Self.encodedURL("\(host)/v1/track")
        let headers = Self.headers(publishableKey: publishableKey)

        let replayCount = RadarReplayBuffer.sharedInstance.flushableReplays.count
        RadarLogger.shared.log(level: .debug, message: "Checking replays in API client | replayCount = \(replayCount)")

        if options.replay == .all && replayCount > 0 && !verified {
            // The track goes out as a replay flush, so it has a POST /v1/track/replay span and no POST /v1/track span.
            traceSpan?.markReplayed()
            let buffer = RadarReplayBuffer.sharedInstance
            buffer.flushReplays(withCompletionHandler: params, parentSpan: traceSpan) { status, _ in
                if status != .success {
                    RadarLogger.shared.log(level: .debug, message: "Failed to flush replays")
                    Self.objc?.delegateDidFail(status: status)

                    // Generates offline events on track failure, when offlineEventGenerationEnabled is on.
                    if let location {
                        RadarOfflineEventManager.handleTrackFailure(location)
                    }

                    completionHandler(status, nil, nil, nil, nil, Self.offlineConfigAfterTrackFailure(at: location), nil)
                } else {
                    RadarLogger.shared.log(level: .debug, message: "Successfully flushed replays")
                    RadarState.shared.lastFailedStoppedLocation = nil
                    RadarSettings.updateLastTrackedTime()
                    completionHandler(status, nil, nil, nil, nil, nil, nil)
                }
            }
            return
        }

        let handleResponse: RadarAPIHelper.Completion = { status, res, _ in
            self.handleTrackResponse(
                status: status, res: res, request: request, builder: builder, traceSpan: traceSpan,
                completionHandler: completionHandler)
        }
        let span = traceSpan?.child("POST /v1/track", kind: .client)
        trackQueue.enqueue(trace: span) { trace, done in
            // The next track waits for this response, not for the client's handling of it.
            let finish: RadarAPIHelper.Completion = { status, res, error in
                done()
                handleResponse(status, res, error)
            }
            if verified, let preparedFraudPayload {
                self.apiHelper.request(
                    withMethod: "POST", url: url, headers: headers, params: params, logPayload: true,
                    prepareRequest: { request, error in
                        do {
                            return try preparedFraudPayload.prepareRequest(request)
                        } catch let preparationError {
                            error?.pointee = preparationError as NSError
                            return nil
                        }
                    },
                    preparationFailureHandler: { _ in
                        done()
                        completionHandler(.errorBadRequest, nil, nil, nil, nil, nil, nil)
                    },
                    trace: trace,
                    completionHandler: finish)
            } else {
                self.apiHelper.request(
                    withMethod: "POST", url: url, headers: headers, params: params, logPayload: true,
                    prepareRequest: nil, preparationFailureHandler: nil, trace: trace, completionHandler: finish)
            }
        }
    }

    // MARK: - Replays

    @objc(flushReplays:completionHandler:)
    func flushReplays(
        _ replays: [[AnyHashable: Any]],
        completionHandler: @escaping RadarFlushReplaysAPICompletionHandler
    ) {
        flushReplays(replays, traceSpan: nil, completionHandler: completionHandler)
    }

    @objc(flushReplays:traceSpan:completionHandler:)
    func flushReplays(
        _ replays: [[AnyHashable: Any]],
        traceSpan: RadarTraceSpan?,
        completionHandler: @escaping RadarFlushReplaysAPICompletionHandler
    ) {
        guard let publishableKey = RadarSettings.publishableKey else {
            return completionHandler(.errorPublishableKey, nil)
        }

        let url = Self.encodedURL("\(RadarSettings.host)/v1/track/replay")
        let span = traceSpan?.child("POST /v1/track/replay", kind: .client)
        span?.setInteger(Int64(replays.count), forKey: "radar.replay.count")

        replayApiHelper.request(
            withMethod: "POST", url: url, headers: Self.headers(publishableKey: publishableKey),
            params: ["replays": replays], logPayload: false, prepareRequest: nil, preparationFailureHandler: nil,
            trace: span
        ) { status, res, _ in
            let events = RadarEvent.events(from: res?["events"])
            let user = res?["user"].flatMap { RadarUser(object: $0) }
            if let events, !events.isEmpty {
                Self.objc?.delegateDidReceiveEvents(events, user: user)
            }

            completionHandler(status, res)
        }
    }
}
