//
//  RadarVerificationManager+TrackVerified.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import Foundation

// Objective-C callers use the interface in RadarVerifiedTrackContext+Internal.h. The test target imports that header, so
// the Swift name is different from the Objective-C name. Otherwise the tests see two types with the same name.
/// The verified fields of a track request. `RadarAPIClient` sends a verified track when it gets a context, and a track
/// that is not verified when the context is nil.
@objc(RadarVerifiedTrackContext)
@objcMembers
final class RadarVerifiedContext: NSObject {
    var preparedFraudPayload: RadarPreparedFraudPayload?
    var expectedCountryCode: String?
    var expectedStateCode: String?
    var expectedAddress: String?
    var reason: String?
    var transactionId: String?
    var revealRiskId: String?
    /// The `_id` of the IP-only check that asked for this precise check (step-up).
    var previousCheckId: String?
    var useSecondaryVerifiedHost = false
}

extension RadarVerificationManager {
    /// Runs a trackVerified call. The Objective-C `trackVerifiedWithOptions:linkStepUp:completionHandler:` calls this
    /// with itself as the host. `host` gives the manager state and the Objective-C calls that Swift can't make yet.
    ///
    /// `options.verificationLevel` `.ip` runs an IP-only check when the app has no location permission. Any other value
    /// runs a precise check. `linkStepUp` is true only for the public trackVerified calls: they keep the step-up link
    /// from an IP-only check to the next precise check.
    @objc(trackVerifiedWithHost:options:linkStepUp:completionHandler:)
    static func trackVerified(
        host: RadarVerificationManagerSwiftHost,
        options: RadarTrackVerifiedOptions,
        linkStepUp: Bool,
        completionHandler: ((RadarStatus, RadarVerifiedLocationToken?) -> Void)?
    ) {
        TrackVerifiedCall(host: host, options: options, linkStepUp: linkStepUp, completionHandler: completionHandler)
            .run()
    }
}

/// Carries a value that isn't `Sendable` to the main thread or to a task. The value is used on one thread at a time.
private struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
}

/// Runs `body` now when this is the main thread. Otherwise it runs `body` later on the main thread.
private func runOnMainThread(_ body: @escaping @MainActor () -> Void) {
    if Thread.isMainThread {
        MainActor.assumeIsolated(body)
    } else {
        let body = UncheckedSendable(value: body)
        Task { @MainActor in body.value() }
    }
}

/// One trackVerified call. Its values do not change while it runs.
private final class TrackVerifiedCall: @unchecked Sendable {
    private let host: RadarVerificationManagerSwiftHost
    private let rangeBeacons: Bool
    private let desiredAccuracy: RadarTrackingOptionsDesiredAccuracy
    private let reason: String
    private let transactionId: String?
    private let verificationLevel: RadarVerificationLevel
    private let linkStepUp: Bool
    private let foreground: Bool
    private let trace: RadarTraceSpan
    private let completionHandler: ((RadarStatus, RadarVerifiedLocationToken?) -> Void)?

    init(
        host: RadarVerificationManagerSwiftHost,
        options: RadarTrackVerifiedOptions,
        linkStepUp: Bool,
        completionHandler: ((RadarStatus, RadarVerifiedLocationToken?) -> Void)?
    ) {
        self.host = host
        rangeBeacons = options.beacons
        desiredAccuracy = options.desiredAccuracy
        reason = options.reason ?? "manual"
        transactionId = options.transactionId
        verificationLevel = options.verificationLevel
        self.linkStepUp = linkStepUp
        foreground = host.readForegroundOnMainThread()

        // Every exit calls completionHandler on the main thread, so the wrapper ends the root on each of them. reason
        // and transactionId can come from the app, so they're never recorded.
        trace = RadarTraceSpan.start("radar.track_verified")
        trace.setRequestedVerificationLevel(verificationLevel)
        if verificationLevel == .ip {
            // An IP-level call can run an IP-only check, where desiredAccuracy and beacons have no effect. Its span
            // gets them only when a precise check runs.
            trace.recordAppContextWithForeground(foreground)
        } else {
            trace.recordTrack(desiredAccuracy: desiredAccuracy, beacons: rangeBeacons, foreground: foreground)
        }
        trace.setVerifiedFailover(false)
        self.completionHandler = trace.endingTrackVerifiedHandler(completionHandler)
    }

    func run() {
        getVerifiedConfig { status, config, useSecondaryVerifiedHost in
            guard status == .success, let config else {
                self.complete(status)
                return
            }

            self.resolveLocation { status, location in
                guard status == .success else {
                    self.complete(status)
                    return
                }

                self.prepareVerifiedTrack(
                    location: location, config: config, useSecondaryVerifiedHost: useSecondaryVerifiedHost)
            }
        }
    }

    /// Every exit calls this. It runs on the main thread: a failure goes to the delegate, then the result goes to the
    /// completion handler.
    private func complete(_ status: RadarStatus, token: RadarVerifiedLocationToken? = nil) {
        let token = UncheckedSendable(value: token)
        runOnMainThread {
            if status != .success {
                self.host.didFail(status: status)
            }
            self.completionHandler?(status, token.value)
        }
    }

    /// Gets the verified config. When the primary verified host does not send a Radar response (a response with meta),
    /// it asks the secondary verified host once.
    private func getVerifiedConfig(completion: @escaping (RadarStatus, RadarConfig?, Bool) -> Void) {
        let appAttestKeyId = RadarSDKFraud.shared?.appAttestKeyId()
        host.getVerifiedConfig(
            useSecondaryVerifiedHost: false, appAttestKeyId: appAttestKeyId, traceSpan: trace
        ) { status, config in
            if config?.meta != nil {
                completion(status, config, false)
                return
            }

            RadarLogger.shared.info(
                "trackVerified: primary verified host returned non-Radar response, retrying on secondary")

            self.trace.setVerifiedFailover(true)
            self.host.getVerifiedConfig(
                useSecondaryVerifiedHost: true, appAttestKeyId: appAttestKeyId, traceSpan: self.trace
            ) { status, config in
                completion(status, config, true)
            }
        }
    }

    /// Gets the location for the check. A success with a nil location means an IP-only check: no beacons, no location
    /// request, and no permission prompt.
    private func resolveLocation(completion: @escaping (RadarStatus, CLLocation?) -> Void) {
        if verificationLevel == .ip && !host.canGetLocationWithoutPrompt() {
            // Each IP-only check starts a new step-up attempt.
            if linkStepUp {
                host.stepUpLink = nil
            }
            trace.setVerificationLevel(.ip)
            completion(.success, nil)
            return
        }

        trace.setVerificationLevel(.precise)
        if verificationLevel == .ip {
            trace.recordLocationRequest(desiredAccuracy: desiredAccuracy, beacons: rangeBeacons)
        }

        host.getLocation(
            desiredAccuracy: desiredAccuracy,
            completionHandler: trace.tracingLocationHandler { status, location, _ in
                // A precise check never falls back to IP, so a success without a location is a location error.
                if status == .success && location == nil {
                    completion(.errorLocation, nil)
                    return
                }
                completion(status, location)
            }
        )
    }

    /// Makes the fraud request preparer, gets the beacons if the call asks for them, then sends the request.
    private func prepareVerifiedTrack(location: CLLocation?, config: RadarConfig, useSecondaryVerifiedHost: Bool) {
        let requestPreparerFactory = host.requestPreparerFactory
        guard NSClassFromString("RadarSDKFraud") != nil || requestPreparerFactory != nil else {
            RadarLogger.shared.error("A compatible Radar Fraud SDK is required for verified requests.")
            complete(.errorPlugin)
            return
        }

        var preparerOptions: [String: Any] = [:]
        if let location {
            preparerOptions["location"] = location
        }
        if let nonce = config.nonce {
            preparerOptions["nonce"] = nonce
        }
        if let appAttestKeyId = config.appAttestKeyId {
            preparerOptions["appAttestKeyId"] = appAttestKeyId
        }
        let requestPreparer =
            requestPreparerFactory?(preparerOptions) ?? RadarTrackVerifiedRequestPreparer(options: preparerOptions)

        let revealRiskId = RadarRevealRiskManager.shared.revealRiskId

        let sendWithBeacons: ([RadarBeacon]?) -> Void = { beacons in
            self.sendVerifiedTrack(
                location: location,
                beacons: beacons,
                requestPreparer: requestPreparer,
                revealRiskId: revealRiskId,
                useSecondaryVerifiedHost: useSecondaryVerifiedHost
            )
        }

        if rangeBeacons, let location {
            collectBeacons(near: location, completion: sendWithBeacons)
        } else {
            sendWithBeacons(nil)
        }
    }

    /// Gives the continuously ranged beacons near `location`. If there are none, it searches for beacons and ranges
    /// them. `completion` gets nil when ranging fails.
    private func collectBeacons(near location: CLLocation, completion: @escaping ([RadarBeacon]?) -> Void) {
        let completion = UncheckedSendable(value: completion)
        runOnMainThread {
            guard let continuousBeacons = RadarContinuousBeaconManager.shared.beacons(near: location) else {
                self.trace.setBeaconSource("search")
                self.rangeBeacons(near: location, completion: completion.value)
                return
            }

            self.trace.setBeaconSource("continuous")
            RadarLogger.shared.debug("Using continuously ranged beacons | beacons.count = \(continuousBeacons.count)")
            completion.value(continuousBeacons)
        }
    }

    /// Searches for the beacons near `location`, then ranges them one time. `completion` gets nil when ranging fails,
    /// and an empty array when the search finds no beacons.
    private func rangeBeacons(near location: CLLocation, completion: @escaping ([RadarBeacon]?) -> Void) {
        host.searchBeacons(near: location, traceSpan: trace) { status, beacons, beaconUUIDs in
            let result = UncheckedSendable(value: (beacons, beaconUUIDs))
            // Continuous ranging couldn't serve this request, so it ranges this search's beacons from now on rather
            // than searching again itself.
            runOnMainThread {
                RadarContinuousBeaconManager.shared.handleSearch(
                    from: location, status: status, beaconUUIDs: result.value.1, beacons: result.value.0)
            }

            let rangeCompletion: (RadarStatus, [RadarBeacon]?) -> Void = { rangeStatus, rangedBeacons in
                completion(rangeStatus == .success ? rangedBeacons : nil)
            }

            if let beaconUUIDs, !beaconUUIDs.isEmpty {
                let handler = UncheckedSendable(value: self.trace.tracingBeaconHandler(rangeCompletion, mode: "uuids"))
                runOnMainThread {
                    RadarOneShotBeaconManager.shared.rangeBeaconUUIDs(beaconUUIDs, completionHandler: handler.value)
                }
            } else if let beacons, !beacons.isEmpty {
                let handler = UncheckedSendable(
                    value: self.trace.tracingBeaconHandler(rangeCompletion, mode: "beacons"))
                runOnMainThread {
                    RadarOneShotBeaconManager.shared.rangeBeacons(result.value.0 ?? [], completionHandler: handler.value)
                }
            } else {
                completion([])
            }
        }
    }

    /// Prepares the fraud payload, then sends the verified track request. A nil location sends an IP-only check.
    private func sendVerifiedTrack(
        location: CLLocation?,
        beacons: [RadarBeacon]?,
        requestPreparer: RadarTrackVerifiedRequestPreparer,
        revealRiskId: String?,
        useSecondaryVerifiedHost: Bool
    ) {
        guard RadarSettings.publishableKey != nil else {
            complete(.errorPublishableKey)
            return
        }

        let prepareHandler = trace.tracingFraudPrepareHandler { prepareStatus, payload, error in
            guard prepareStatus == .success, let payload, error == nil else {
                self.complete(prepareStatus == .success ? .errorUnknown : prepareStatus)
                return
            }
            // Anonymous requests omit the install ID required by encrypted payloads.
            if RadarSettings.anonymousTrackingEnabled {
                self.complete(.errorUnknown)
                return
            }

            let context = RadarVerifiedContext()
            context.preparedFraudPayload = payload
            context.expectedCountryCode = self.host.expectedCountryCode
            context.expectedStateCode = self.host.expectedStateCode
            context.expectedAddress = self.host.expectedAddress
            context.reason = self.reason
            context.transactionId = self.transactionId
            context.revealRiskId = revealRiskId
            // An IP-only check never links to an earlier check.
            context.previousCheckId = self.linkStepUp && location != nil ? self.matchingPreviousCheckId() : nil
            context.useSecondaryVerifiedHost = useSecondaryVerifiedHost

            // Save the link for the user that sends the request. The app can change the user while the request is in
            // flight.
            let requestUserId = RadarSettings.userId
            self.host.sendVerifiedTrack(
                location: location,
                beacons: beacons,
                foreground: self.foreground,
                verifiedContext: context,
                traceSpan: self.trace
            ) { status, config, token in
                self.handleResponse(
                    location: location, requestUserId: requestUserId, status: status, config: config, token: token)
            }
        }

        let prepare = UncheckedSendable(value: (requestPreparer, prepareHandler))
        Task {
            let (status, payload, error) = await prepare.value.0.preparePayload()
            prepare.value.1(status, payload, error)
        }
    }

    private func handleResponse(
        location: CLLocation?,
        requestUserId: String?,
        status: RadarStatus,
        config: RadarConfig?,
        token: RadarVerifiedLocationToken?
    ) {
        if status == .success, let config {
            RadarRevealRiskManager.shared.revealRiskId = nil
            host.updateTrackingFromMeta(config.meta)
        }

        if status == .success && linkStepUp {
            updateStepUpLinkAfterCheck(location: location, token: token, userId: requestUserId)
        }

        // Only a precise token is cached, so getVerifiedLocationToken and startTrackingVerified keep returning precise
        // tokens.
        if let token, location != nil {
            host.lastToken = token
            host.lastTokenSystemUptime = ProcessInfo.processInfo.systemUptime
            host.lastTokenBeacons = rangeBeacons
        }

        complete(status, token: token)
    }
}

// The step-up link.
extension TrackVerifiedCall {
    private func matchingPreviousCheckId() -> String? {
        // Two nil values are equal.
        guard let link = host.stepUpLink, link.userId == RadarSettings.userId, link.reason == reason,
            link.transactionId == transactionId
        else {
            return nil
        }
        return link.previousCheckId
    }

    /// Call this only after a successful check.
    private func updateStepUpLinkAfterCheck(location: CLLocation?, token: RadarVerifiedLocationToken?, userId: String?) {
        if location != nil {
            // A successful precise check ends the step-up attempt, also when the link did not match (the app started a
            // new attempt).
            host.stepUpLink = nil
        } else if let token, let checkId = token._id, !checkId.isEmpty, token.requiredVerificationLevel == .precise {
            host.stepUpLink = RadarStepUpLink(
                previousCheckId: checkId, userId: userId, reason: reason, transactionId: transactionId)
        }
    }
}
