//
//  RadarVerificationManager.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import Foundation

// Must match the protocol of the same name in RadarVerificationManager.m.
@objc(RadarVerificationManagerSwiftHost)
protocol RadarVerificationManagerSwiftHost: AnyObject {
    var startedInterval: TimeInterval { get set }
    var startedBeacons: Bool { get set }
    var intervalTimer: Timer? { get set }
    var lastToken: RadarVerifiedLocationToken? { get set }
    var lastTokenSystemUptime: TimeInterval { get set }
    var lastTokenBeacons: Bool { get set }
    @objc(lastIPs) var lastIPs: String? { get set }
    var lastIPChangeDeliveredAt: TimeInterval { get set }
    var expectedCountryCode: String? { get set }
    var expectedStateCode: String? { get set }
    var swiftInstance: RadarVerificationManager? { get set }

    // State and Objective-C calls that trackVerified uses. See RadarVerificationManager+TrackVerified.swift.
    var expectedAddress: String? { get }
    var stepUpLink: RadarStepUpLink? { get set }
    /// Tests set this to inject the fraud SDK. Nil uses the installed fraud SDK.
    var requestPreparerFactory: (([String: Any]) -> RadarTrackVerifiedRequestPreparer)? { get }
    /// Reads the app state on the main thread.
    func readForegroundOnMainThread() -> Bool
    func didFail(status: RadarStatus)
    /// The same check that `RadarLocationManager` makes before it fails with `errorPermissions`.
    func canGetLocationWithoutPrompt() -> Bool
    @objc(getLocationWithDesiredAccuracy:completionHandler:)
    func getLocation(
        desiredAccuracy: RadarTrackingOptionsDesiredAccuracy,
        completionHandler: @escaping (RadarStatus, CLLocation?, Bool) -> Void
    )
    func updateTrackingFromMeta(_ meta: RadarMeta?)
    /// `appAttestKeyId` is the fraud SDK's stored App Attest key, sent so the server can confirm it as `aak`.
    @objc(getVerifiedConfigWithSecondaryHost:appAttestKeyId:traceSpan:completionHandler:)
    func getVerifiedConfig(
        useSecondaryVerifiedHost: Bool,
        appAttestKeyId: String?,
        traceSpan: RadarTraceSpan,
        completionHandler: @escaping (RadarStatus, RadarConfig?) -> Void
    )
    @objc(searchBeaconsNear:traceSpan:completionHandler:)
    func searchBeacons(
        near location: CLLocation,
        traceSpan: RadarTraceSpan,
        completionHandler: @escaping (RadarStatus, [RadarBeacon]?, [String]?) -> Void
    )
    /// Sends a verified track. A nil location sends an IP-only check.
    @objc(sendVerifiedTrackWithLocation:beacons:foreground:verifiedContext:traceSpan:completionHandler:)
    func sendVerifiedTrack(  // swiftlint:disable:this function_parameter_count
        location: CLLocation?,
        beacons: [RadarBeacon]?,
        foreground: Bool,
        verifiedContext: RadarVerifiedContext,
        traceSpan: RadarTraceSpan,
        completionHandler: @escaping (RadarStatus, RadarConfig?, RadarVerifiedLocationToken?) -> Void
    )
}

@objc(RadarVerificationManagerSwift)
@objcMembers
final class RadarVerificationManager: NSObject, @unchecked Sendable {

    @objc(sharedInstance)
    static let shared = {
        let sharedLocationManager: RadarLocationManagerSwiftHost? = {
            guard let clas = NSClassFromString("RadarLocationManager") as? NSObject.Type else {
                return nil
            }
            let sharedInstanceSelector = NSSelectorFromString("sharedInstance")
            guard clas.responds(to: sharedInstanceSelector),
                let result = clas.perform(sharedInstanceSelector),
                let instance = result.takeRetainedValue() as? RadarLocationManagerSwiftHost
            else {
                return nil
            }
            return instance
        }()

        let sharedVerificationManager: RadarVerificationManagerSwiftHost? = {
            guard let clas = NSClassFromString("RadarVerificationManager") as? NSObject.Type else {
                return nil
            }
            let sharedInstanceSelector = NSSelectorFromString("sharedInstance")
            guard clas.responds(to: sharedInstanceSelector),
                let result = clas.perform(sharedInstanceSelector),
                let instance = result.takeRetainedValue() as? RadarVerificationManagerSwiftHost
            else {
                return nil
            }
            return instance
        }()

        let instance = RadarVerificationManager(
            apiClient: RadarAPIClient.shared,
            fraudSDK: RadarSDKFraud.shared,
            locationManagerHost: sharedLocationManager,
            verificationManagerHost: sharedVerificationManager,
        )
        sharedVerificationManager?.swiftInstance = instance
        return instance
    }()

    let apiClient: RadarAPIClient
    let fraudSDK: RadarSDKFraud?
    let locationManagerHost: RadarLocationManagerSwiftHost?
    let verificationManagerHost: RadarVerificationManagerSwiftHost?

    private let sharingLock = NSLock()

    // all properties are currently backed by the ObjectiveC instance, which can be directly translated to
    // swift properties once we complete migration of the entire class and verify correctness.
    private var lastToken: RadarVerifiedLocationToken? {
        get { return verificationManagerHost?.lastToken }
        set { verificationManagerHost?.lastToken = newValue }
    }
    private var lastTokenSystemUptime: TimeInterval {
        get { return verificationManagerHost?.lastTokenSystemUptime ?? 0 }
        set { verificationManagerHost?.lastTokenSystemUptime = newValue }
    }
    private var expectedStateCode: String? {
        get { return verificationManagerHost?.expectedStateCode }
        set { verificationManagerHost?.expectedStateCode = newValue }
    }
    private var expectedCountryCode: String? {
        get { return verificationManagerHost?.expectedCountryCode }
        set { verificationManagerHost?.expectedCountryCode = newValue }
    }

    init(
        apiClient: RadarAPIClient,
        fraudSDK: RadarSDKFraud?,
        locationManagerHost: RadarLocationManagerSwiftHost?,
        verificationManagerHost: RadarVerificationManagerSwiftHost?
    ) {
        self.apiClient = apiClient
        self.fraudSDK = fraudSDK
        self.locationManagerHost = locationManagerHost
        self.verificationManagerHost = verificationManagerHost
    }

    public func trackVerified() async -> (RadarStatus, RadarVerifiedLocationToken?) {
        // TODO: implement track verified
        return (.errorUnknown, nil)
    }

    public func trackVerified(beacons: Bool, desiredAccuracy: RadarTrackingOptionsDesiredAccuracy, reason: String?, transactionId: String?) async -> (RadarStatus, RadarVerifiedLocationToken?) {
        // TODO: implement track verified
        return (.errorUnknown, nil)
    }

    public func startTrackingVerified(interval: TimeInterval) {
        // TODO: implement start tracking verified
    }

    func stopTrackingVerified() {
        // TODO: implement stop tracking verified
    }

    func updateMonitoringState() {
        // TODO: implement update monitoring state
    }

    func getVerifiedLocationToken(beacons: Bool, desiredAccuracy: RadarTrackingOptionsDesiredAccuracy) async -> RadarVerifiedLocationToken? {
        return nil
    }

    func clearVerifiedLocationToken() {
        sharingLock.lock()
        self.lastToken = nil
        sharingLock.unlock()
    }

    func isLastTokenValid() -> Bool {
        sharingLock.lock()
        let lastToken = self.lastToken
        let lastTokenSystemUptime = self.lastTokenSystemUptime
        sharingLock.unlock()

        guard let lastToken else {
            return false
        }

        let timeElapsed = ProcessInfo.processInfo.systemUptime - lastTokenSystemUptime
        let tokenPassed = lastToken.passed

        let tokenValid = timeElapsed < lastToken.expiresIn && tokenPassed

        RadarLogger.debug(
            "Last token \(tokenValid ? "valid" : "invalid") | lastToken.expiresIn = \(lastToken.expiresIn); lastTokenElapsed = \(timeElapsed); lastToken.passed = \(lastToken.passed)"
        )

        return tokenValid
    }

    func setExpectedJurisdiction(countryCode: String?, stateCode: String?) {
        sharingLock.lock()
        self.expectedStateCode = stateCode
        self.expectedCountryCode = countryCode
        sharingLock.unlock()
    }

    func isSharing() -> Bool {
        return fraudSDK?.isSharing() ?? false
    }

    func clearSharing() {
        fraudSDK?.clearSharing()
    }
}
