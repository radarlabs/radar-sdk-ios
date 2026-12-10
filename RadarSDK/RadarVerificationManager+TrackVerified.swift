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

/// Carries a value that isn't `Sendable` across an actor hop or a continuation. The value is used on one thread at a
/// time.
struct UncheckedSendable<Value>: @unchecked Sendable {
    let value: Value
}

/// One trackVerified call. Its values do not change while it runs.
final class TrackVerifiedCall: @unchecked Sendable {
    private let host: RadarVerificationManagerSwiftHost
    private let rangeBeacons: Bool
    private let desiredAccuracy: RadarTrackingOptionsDesiredAccuracy
    private let reason: String
    private let transactionId: String?
    private let verificationLevel: RadarVerificationLevel
    private let linkStepUp: Bool
    private let foreground: Bool
    private let trace: RadarTraceSpan

    init(host: RadarVerificationManagerSwiftHost, options: RadarTrackVerifiedOptions, linkStepUp: Bool) async {
        self.host = host
        rangeBeacons = options.beacons
        desiredAccuracy = options.desiredAccuracy
        reason = options.reason ?? "manual"
        transactionId = options.transactionId
        verificationLevel = options.verificationLevel
        self.linkStepUp = linkStepUp
        foreground = await RadarUtils.foreground

        // run() ends the root on every exit. reason and transactionId can come from the app, so they're never
        // recorded.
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
    }

    /// Runs the call. On every exit, a failure goes to the delegate and the root span ends, on the main thread, before
    /// this returns.
    func run() async -> (RadarStatus, RadarVerifiedLocationToken?) {
        let (status, token) = await verify()
        await MainActor.run {
            if status != .success {
                self.host.didFail(status: status)
            }
            self.trace.end(status: status)
        }
        return (status, token)
    }

    private func verify() async -> (RadarStatus, RadarVerifiedLocationToken?) {
        let (configStatus, verifiedConfig) = await getVerifiedConfig()
        guard configStatus == .success, let verifiedConfig else {
            return (configStatus, nil)
        }

        let (locationStatus, location) = await resolveLocation()
        guard locationStatus == .success else {
            return (locationStatus, nil)
        }

        return await prepareVerifiedTrack(
            location: location, config: verifiedConfig.config,
            useSecondaryVerifiedHost: verifiedConfig.useSecondaryVerifiedHost)
    }

    /// Gets the verified config. When the primary verified host does not send a Radar response (a response with meta),
    /// it asks the secondary verified host once.
    private func getVerifiedConfig() async -> (RadarStatus, VerifiedConfig?) {
        let (status, config) = await getVerifiedConfig(useSecondaryVerifiedHost: false)
        if let config, config.meta != nil {
            return (status, VerifiedConfig(config: config, useSecondaryVerifiedHost: false))
        }

        RadarLogger.shared.info("trackVerified: primary verified host returned non-Radar response, retrying on secondary")

        trace.setVerifiedFailover(true)
        let (secondaryStatus, secondaryConfig) = await getVerifiedConfig(useSecondaryVerifiedHost: true)
        return (secondaryStatus, secondaryConfig.map { VerifiedConfig(config: $0, useSecondaryVerifiedHost: true) })
    }

    private func getVerifiedConfig(useSecondaryVerifiedHost: Bool) async -> (RadarStatus, RadarConfig?) {
        let result = await withCheckedContinuation { continuation in
            host.getVerifiedConfig(useSecondaryVerifiedHost: useSecondaryVerifiedHost, traceSpan: trace) { status, config in
                continuation.resume(returning: (status, config))
            }
        }
        return result
    }

    /// Gets the location for the check. A success with a nil location means an IP-only check: no beacons, no location
    /// request, and no permission prompt.
    private func resolveLocation() async -> (RadarStatus, CLLocation?) {
        if verificationLevel == .ip && !host.canGetLocationWithoutPrompt() {
            // Each IP-only check starts a new step-up attempt.
            if linkStepUp {
                host.stepUpLink = nil
            }
            trace.setVerificationLevel(.ip)
            return (.success, nil)
        }

        trace.setVerificationLevel(.precise)
        if verificationLevel == .ip {
            trace.recordLocationRequest(desiredAccuracy: desiredAccuracy, beacons: rangeBeacons)
        }

        let result = await withCheckedContinuation { continuation in
            host.getLocation(
                desiredAccuracy: desiredAccuracy,
                completionHandler: trace.tracingLocationHandler { status, location, _ in
                    continuation.resume(returning: UncheckedSendable(value: (status, location)))
                }
            )
        }
        let (status, location) = result.value

        // A precise check never falls back to IP, so a success without a location is a location error.
        if status == .success && location == nil {
            return (.errorLocation, nil)
        }
        return (status, location)
    }

    /// Makes the fraud request preparer, gets the beacons if the call asks for them, then sends the request.
    private func prepareVerifiedTrack(
        location: CLLocation?,
        config: RadarConfig,
        useSecondaryVerifiedHost: Bool
    ) async -> (RadarStatus, RadarVerifiedLocationToken?) {
        let requestPreparerFactory = host.requestPreparerFactory
        guard NSClassFromString("RadarSDKFraud") != nil || requestPreparerFactory != nil else {
            RadarLogger.shared.error("A compatible Radar Fraud SDK is required for verified requests.")
            return (.errorPlugin, nil)
        }

        var preparerOptions: [String: Any] = [:]
        if let location {
            preparerOptions["location"] = location
        }
        if let nonce = config.nonce {
            preparerOptions["nonce"] = nonce
        }
        let requestPreparer =
            requestPreparerFactory?(preparerOptions) ?? RadarTrackVerifiedRequestPreparer(options: preparerOptions)

        let revealRiskId = RadarRevealRiskManager.shared.revealRiskId

        var beacons: [RadarBeacon]?
        if rangeBeacons, let location {
            beacons = await collectBeacons(near: location)
        }

        return await sendVerifiedTrack(
            location: location,
            beacons: beacons,
            requestPreparer: requestPreparer,
            revealRiskId: revealRiskId,
            useSecondaryVerifiedHost: useSecondaryVerifiedHost
        )
    }

    /// Gives the continuously ranged beacons near `location`. If there are none, it searches for beacons and ranges
    /// them. Returns nil when ranging fails.
    private func collectBeacons(near location: CLLocation) async -> [RadarBeacon]? {
        let continuousBeacons = await MainActor.run {
            UncheckedSendable(value: RadarContinuousBeaconManager.shared.beacons(near: location))
        }.value

        guard let continuousBeacons else {
            trace.setBeaconSource("search")
            return await rangeBeacons(near: location)
        }

        trace.setBeaconSource("continuous")
        RadarLogger.shared.debug("Using continuously ranged beacons | beacons.count = \(continuousBeacons.count)")
        return continuousBeacons
    }

    /// Searches for the beacons near `location`, then ranges them one time. Returns nil when ranging fails, and an
    /// empty array when the search finds no beacons.
    private func rangeBeacons(near location: CLLocation) async -> [RadarBeacon]? {
        let search = await withCheckedContinuation { continuation in
            host.searchBeacons(near: location, traceSpan: trace) { status, beacons, beaconUUIDs in
                continuation.resume(returning: UncheckedSendable(value: (status, beacons, beaconUUIDs)))
            }
        }
        let (status, beacons, beaconUUIDs) = search.value

        // Continuous ranging couldn't serve this request, so it ranges this search's beacons from now on rather than
        // searching again itself.
        await MainActor.run {
            RadarContinuousBeaconManager.shared.handleSearch(
                from: location, status: status, beaconUUIDs: search.value.2, beacons: search.value.1)
        }

        if let beaconUUIDs, !beaconUUIDs.isEmpty {
            return await rangeOnce(mode: "uuids") { manager, handler in
                manager.rangeBeaconUUIDs(beaconUUIDs, completionHandler: handler)
            }
        } else if let beacons, !beacons.isEmpty {
            return await rangeOnce(mode: "beacons") { manager, handler in
                manager.rangeBeacons(search.value.1 ?? [], completionHandler: handler)
            }
        }
        return []
    }

    /// Starts one-shot ranging on the main thread with `start`, traced as `mode`. Returns nil when ranging fails.
    private func rangeOnce(
        mode: String,
        start: @escaping @MainActor @Sendable (RadarOneShotBeaconManager, @escaping RadarBeaconCompletionHandler) -> Void
    ) async -> [RadarBeacon]? {
        let ranged = await withCheckedContinuation { continuation in
            let handler = UncheckedSendable(
                value: trace.tracingBeaconHandler(
                    { status, beacons in
                        continuation.resume(returning: UncheckedSendable(value: (status, beacons)))
                    }, mode: mode))
            Task { @MainActor in
                start(RadarOneShotBeaconManager.shared, handler.value)
            }
        }
        let (status, beacons) = ranged.value
        return status == .success ? beacons : nil
    }

    /// Prepares the fraud payload, then sends the verified track request. A nil location sends an IP-only check.
    private func sendVerifiedTrack(
        location: CLLocation?,
        beacons: [RadarBeacon]?,
        requestPreparer: RadarTrackVerifiedRequestPreparer,
        revealRiskId: String?,
        useSecondaryVerifiedHost: Bool
    ) async -> (RadarStatus, RadarVerifiedLocationToken?) {
        guard RadarSettings.publishableKey != nil else {
            return (.errorPublishableKey, nil)
        }

        // The span starts here and ends when the payload is ready.
        let endPrepareSpan = trace.tracingFraudPrepareHandler { _, _, _ in }
        let (prepareStatus, payload, error) = await requestPreparer.preparePayload()
        endPrepareSpan(prepareStatus, payload, error)

        guard prepareStatus == .success, let payload, error == nil else {
            return (prepareStatus == .success ? .errorUnknown : prepareStatus, nil)
        }
        // Anonymous requests omit the install ID required by encrypted payloads.
        if RadarSettings.anonymousTrackingEnabled {
            return (.errorUnknown, nil)
        }

        let context = RadarVerifiedContext()
        context.preparedFraudPayload = payload
        context.expectedCountryCode = host.expectedCountryCode
        context.expectedStateCode = host.expectedStateCode
        context.expectedAddress = host.expectedAddress
        context.reason = reason
        context.transactionId = transactionId
        context.revealRiskId = revealRiskId
        // An IP-only check never links to an earlier check.
        context.previousCheckId = linkStepUp && location != nil ? matchingPreviousCheckId() : nil
        context.useSecondaryVerifiedHost = useSecondaryVerifiedHost

        // Save the link for the user that sends the request. The app can change the user while the request is in
        // flight.
        let requestUserId = RadarSettings.userId
        let response = await withCheckedContinuation { continuation in
            host.sendVerifiedTrack(
                location: location,
                beacons: beacons,
                foreground: foreground,
                verifiedContext: context,
                traceSpan: trace
            ) { status, config, token in
                continuation.resume(returning: UncheckedSendable(value: (status, config, token)))
            }
        }
        let (status, config, token) = response.value

        return handleResponse(
            location: location, requestUserId: requestUserId, status: status, config: config, token: token)
    }

    private func handleResponse(
        location: CLLocation?,
        requestUserId: String?,
        status: RadarStatus,
        config: RadarConfig?,
        token: RadarVerifiedLocationToken?
    ) -> (RadarStatus, RadarVerifiedLocationToken?) {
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

        return (status, token)
    }
}

/// The verified config, and whether it came from the secondary verified host.
private struct VerifiedConfig {
    let config: RadarConfig
    let useSecondaryVerifiedHost: Bool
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
