//
//  RadarTrackVerifiedIPModeTests.swift
//  RadarSDKTests
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import XCTest

@testable import RadarSDK

/// Counts location requests and fails without permission, like `RadarLocationManager`.
private final class CountingLocationManagerMock: RadarLocationManager {
    var requests = 0

    override func getLocationWith(
        _ desiredAccuracy: RadarTrackingOptionsDesiredAccuracy,
        completionHandler: RadarLocationCompletionHandler?
    ) {
        requests += 1
        let status = permissionsHelper.locationAuthorizationStatus()
        guard status == .authorizedWhenInUse || status == .authorizedAlways else {
            completionHandler?(.errorPermissions, nil, false)
            return
        }
        completionHandler?(.success, CLLocation(latitude: 40.0, longitude: -73.0), false)
    }
}

/// `Radar.trackVerified(options:)` with `verificationLevel`, through the shared verification manager.
final class RadarTrackVerifiedIPModeTests: XCTestCase {
    private var helper: MainQueueAPIHelperMock!
    private var permissions: RadarPermissionsHelperMock!
    private var locationManager: CountingLocationManagerMock!
    private var fraudInstance: MockCollectingFraudInstance!
    private var manager: ObjCVerificationManager!
    private var restore: (() -> Void)?

    private var trackURL: String { "\(RadarSettings.verifiedHost)/v1/track" }

    // One response serves the config request and the track request.
    private static var response: [String: Any] {
        [
            "meta": ["code": 200, "config": [:]],
            "nonce": "ip-mode-nonce",
            "_id": "evaluation-id",
            "token": "signed-token",
            "expiresAt": "2030-01-01T00:00:00.000Z",
            "expiresIn": 90,
            "passed": true,
            "events": [],
        ]
    }
    private static let stepUpKeys = ["stepUpPreviousCheckId", "stepUpUserId", "stepUpReason", "stepUpTransactionId"]

    override func setUpWithError() throws {
        try super.setUpWithError()
        let client = RadarAPIClient.sharedInstance()
        let originalHelper = client.apiHelper
        let originalPermissions = client.permissionsHelper
        let originalAnonymous = RadarSettings.anonymousTrackingEnabled
        let originalKey = RadarSettings.publishableKey
        let buffer = RadarReplayBuffer.sharedInstance
        let originalReplays = buffer.mutableReplayBuffer
        let originalUserId = RadarSettings.userId
        let manager = try XCTUnwrap(ObjCVerificationManager.shared)
        self.manager = manager
        restore = {
            client.apiHelper = originalHelper
            client.permissionsHelper = originalPermissions
            RadarSettings.anonymousTrackingEnabled = originalAnonymous
            RadarSettings.publishableKey = originalKey
            buffer.mutableReplayBuffer = originalReplays
            RadarSettings.userId = originalUserId
            for key in Self.stepUpKeys {
                manager.instance.setValue(nil, forKey: key)
            }
            manager.instance.setValue(nil, forKey: "trackVerifiedLocationManager")
            manager.instance.setValue(nil, forKey: "trackVerifiedPayloadFactory")
            manager.instance.setValue(nil, forKey: "lastToken")
        }

        RadarSettings.anonymousTrackingEnabled = false
        RadarSettings.publishableKey = "prj_test_pk_radar_sdk_ios"
        buffer.mutableReplayBuffer = []
        RadarSettings.userId = "user-1"
        // The shared manager keeps the step-up link in memory, so each test starts without one.
        for key in Self.stepUpKeys {
            manager.instance.setValue(nil, forKey: key)
        }

        helper = MainQueueAPIHelperMock()
        helper.mockStatus = .success
        helper.mockResponse = Self.response
        client.apiHelper = helper

        permissions = RadarPermissionsHelperMock()
        locationManager = CountingLocationManagerMock()
        locationManager.permissionsHelper = permissions
        client.permissionsHelper = permissions
        manager.instance.setValue(locationManager, forKey: "trackVerifiedLocationManager")

        fraudInstance = makeCollectedFraudInstance(result: ["payload": MockFraudEnvelope.payload])
        let fraudSDK = try XCTUnwrap(RadarSDKFraud(instance: fraudInstance))
        let factory: @convention(block) ([String: Any]) -> NSObject = { options in
            RadarTrackVerifiedRequestPreparer(fraudSDK: fraudSDK, options: options)
        }
        manager.instance.setValue(factory as AnyObject, forKey: "trackVerifiedPayloadFactory")
        manager.instance.setValue(nil, forKey: "lastToken")
    }

    override func tearDown() {
        restore?()
        restore = nil
        super.tearDown()
    }

    private func trackVerified(
        _ level: RadarVerificationLevel,
        beacons: Bool = false,
        reason: String? = nil,
        transactionId: String? = nil
    ) -> (status: RadarStatus, token: RadarVerifiedLocationToken?) {
        let options = RadarTrackVerifiedOptions()
        options.beacons = beacons
        options.reason = reason
        options.transactionId = transactionId
        options.verificationLevel = level
        let finished = expectation(description: "trackVerified(options:) completes")
        var result: (RadarStatus, RadarVerifiedLocationToken?) = (.errorUnknown, nil)
        Radar.trackVerified(options: options) { status, token in
            result = (status, token)
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)
        return result
    }

    /// The plaintext body of the last track request that the fraud SDK sealed.
    private func sealedTrackBody() throws -> [String: Any] {
        let prepared = try XCTUnwrap(fraudInstance.result?["preparedPayload"] as? MockPreparedFraudPayloadInstance)
        let context = try XCTUnwrap(prepared.capturedOptions.last)
        return try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(context["body"] as? Data)) as? [String: Any]
        )
    }

    func test_ipLevel_authorized_runsAPreciseCheck() throws {
        permissions.mockLocationAuthorizationStatus = .authorizedWhenInUse
        helper.setMockStatus(.errorServer, forMethod: trackURL)

        _ = trackVerified(.ip)

        XCTAssertEqual(locationManager.requests, 1)
        XCTAssertNotNil(fraudInstance.recordedOptions().first?["location"])
        XCTAssertEqual(try sealedTrackBody()["latitude"] as? Double, 40.0)
    }

    func test_ipLevel_denied_runsAnIPOnlyCheck() throws {
        permissions.mockLocationAuthorizationStatus = .denied

        let result = trackVerified(.ip, beacons: true)

        XCTAssertEqual(result.status, .success)
        XCTAssertEqual(result.token?.verificationLevel, .ip)
        XCTAssertEqual(locationManager.requests, 0, "no location request and no prompt")
        XCTAssertEqual(helper.lastUrl, trackURL, "no beacon search")
        let fraudOptions = try XCTUnwrap(fraudInstance.recordedOptions().first)
        XCTAssertNil(fraudOptions["location"])
        XCTAssertEqual(fraudOptions["nonce"] as? String, "ip-mode-nonce")
        let body = try sealedTrackBody()
        for field in ["latitude", "longitude", "accuracy", "locationMetadata"] {
            XCTAssertNil(body[field], "IP-only check must not send \(field)")
        }
        XCTAssertEqual(body["verificationLevel"] as? String, "ip")
        XCTAssertNil(manager.instance.value(forKey: "lastToken"), "an IP token is not cached")
    }

    func test_ipLevel_notDetermined_runsAnIPOnlyCheckWithoutAPrompt() throws {
        permissions.mockLocationAuthorizationStatus = .notDetermined

        let result = trackVerified(.ip)

        XCTAssertEqual(result.status, .success)
        XCTAssertEqual(result.token?.verificationLevel, .ip)
        XCTAssertEqual(locationManager.requests, 0)
    }

    func test_ipLevel_denied_reportsTheMockedLocationAuthorization() throws {
        permissions.mockLocationAuthorizationStatus = .denied

        XCTAssertEqual(trackVerified(.ip).status, .success)

        XCTAssertEqual(try sealedTrackBody()["locationAuthorization"] as? String, "DENIED")
    }

    // Both values, so one of them differs from whatever the simulator reports.
    func test_ipLevel_reportsTheMockedLocationAccuracyAuthorization() throws {
        permissions.mockLocationAuthorizationStatus = .denied
        for (accuracy, expected) in [(CLAccuracyAuthorization.fullAccuracy, "FULL"), (.reducedAccuracy, "REDUCED")] {
            permissions.mockLocationAccuracyAuthorization = accuracy

            XCTAssertEqual(trackVerified(.ip).status, .success)

            XCTAssertEqual(try sealedTrackBody()["locationAccuracyAuthorization"] as? String, expected)
        }
    }

    func test_preciseLevel_denied_failsWithPermissionsError() {
        permissions.mockLocationAuthorizationStatus = .denied

        let result = trackVerified(.precise)

        XCTAssertEqual(result.status, .errorPermissions)
        XCTAssertEqual(locationManager.requests, 1)
        XCTAssertTrue(fraudInstance.recordedOptions().isEmpty)
    }

    func test_trackVerifiedOptions_verificationLevelDefaultsToPrecise() {
        let options = RadarTrackVerifiedOptions()
        XCTAssertEqual(options.verificationLevel, .precise)

        options.verificationLevel = .ip
        XCTAssertEqual(
            (options.value(forKey: "verificationLevel") as? NSNumber)?.intValue,
            RadarVerificationLevel.ip.rawValue
        )
    }
}

// MARK: - Step-up link

extension RadarTrackVerifiedIPModeTests {

    /// Runs a check that succeeds with a response that has the given check `_id`, and returns the request body.
    private func check(
        _ level: RadarVerificationLevel,
        permission: CLAuthorizationStatus,
        id: String,
        stepUp: Bool = false,
        reason: String = "trade",
        transactionId: String = "action-1"
    ) throws -> [String: Any] {
        permissions.mockLocationAuthorizationStatus = permission
        var response = Self.response
        response["_id"] = id
        // A precise JWS response needs a user with a location.
        response["user"] = ["_id": "user-id", "location": ["coordinates": [-73.0, 40.0]]]
        if stepUp {
            response["requiredVerificationLevel"] = "precise"
        }
        helper.mockResponse = response
        let result = trackVerified(level, reason: reason, transactionId: transactionId)
        XCTAssertEqual(result.status, .success)
        return try sealedTrackBody()
    }

    /// An IP-only check (no permission). By default the server asks for a precise check.
    @discardableResult
    private func ipCheck(_ id: String, stepUp: Bool = true) throws -> [String: Any] {
        let body = try check(.ip, permission: .denied, id: id, stepUp: stepUp)
        XCTAssertNil(body["latitude"])
        XCTAssertEqual(body["verificationLevel"] as? String, "ip")
        return body
    }

    private func preciseCheck(reason: String = "trade", transactionId: String = "action-1") throws -> [String: Any] {
        try check(.precise, permission: .authorizedWhenInUse, id: "precise-check", reason: reason, transactionId: transactionId)
    }

    func test_stepUp_preciseCheckSendsTheIPCheckIdOnce() throws {
        try ipCheck("ip-check-1")

        XCTAssertEqual(try preciseCheck()["previousCheckId"] as? String, "ip-check-1")
        XCTAssertNil(try preciseCheck()["previousCheckId"], "the link is used once")
    }

    func test_stepUp_ipLevelWithPermissionIsAPreciseCheckAndSendsTheId() throws {
        try ipCheck("ip-check-1")

        let body = try check(.ip, permission: .authorizedWhenInUse, id: "precise-check")
        XCTAssertNotNil(body["latitude"])
        XCTAssertEqual(body["previousCheckId"] as? String, "ip-check-1")
    }

    func test_stepUp_ipResponseWithoutStepUpDoesNotLink() throws {
        try ipCheck("ip-check-1", stepUp: false)

        XCTAssertNil(try preciseCheck()["previousCheckId"])
    }

    func test_stepUp_ipRequestNeverSendsTheId() throws {
        try ipCheck("ip-check-1")

        XCTAssertNil(try ipCheck("ip-check-2")["previousCheckId"])
    }

    func test_stepUp_secondIPCheckWithoutStepUpResetsTheLink() throws {
        try ipCheck("ip-check-1")
        try ipCheck("ip-check-2", stepUp: false)

        XCTAssertNil(try preciseCheck()["previousCheckId"])
    }

    func test_stepUp_differentReasonDoesNotLinkAndEndsTheAttempt() throws {
        try ipCheck("ip-check-1")

        XCTAssertNil(try preciseCheck(reason: "withdraw")["previousCheckId"])
        XCTAssertNil(try preciseCheck()["previousCheckId"], "a new attempt started")
    }

    func test_stepUp_differentTransactionIdDoesNotLink() throws {
        try ipCheck("ip-check-1")

        XCTAssertNil(try preciseCheck(transactionId: "action-2")["previousCheckId"])
    }

    func test_stepUp_differentUserDoesNotLink() throws {
        try ipCheck("ip-check-1")

        RadarSettings.userId = "user-2"
        XCTAssertNil(try preciseCheck()["previousCheckId"])
    }

    func test_stepUp_linkBelongsToTheUserThatSentTheIPCheck() throws {
        let trackURL = trackURL
        helper.onRequest = { url in
            if url == trackURL { RadarSettings.userId = "user-2" }
        }
        try ipCheck("ip-check-1")
        helper.onRequest = nil

        RadarSettings.userId = "user-1"
        XCTAssertEqual(try preciseCheck()["previousCheckId"] as? String, "ip-check-1")
    }

    func test_stepUp_failedPreciseCheckKeepsTheLinkForTheRetry() throws {
        try ipCheck("ip-check-1")

        permissions.mockLocationAuthorizationStatus = .denied
        XCTAssertEqual(trackVerified(.precise, reason: "trade", transactionId: "action-1").status, .errorPermissions)

        XCTAssertEqual(try preciseCheck()["previousCheckId"] as? String, "ip-check-1")
    }

    func test_stepUp_trackVerifiedWithoutOptionsSendsTheIdAndEndsTheLink() throws {
        try ipCheck("ip-check-1")

        permissions.mockLocationAuthorizationStatus = .authorizedWhenInUse
        var response = Self.response
        response["user"] = ["_id": "user-id", "location": ["coordinates": [-73.0, 40.0]]]
        helper.mockResponse = response
        let finished = expectation(description: "trackVerified(beacons:desiredAccuracy:reason:transactionId:) completes")
        Radar.trackVerified(beacons: false, desiredAccuracy: .medium, reason: "trade", transactionId: "action-1") { status, _ in
            XCTAssertEqual(status, .success)
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)
        XCTAssertEqual(try sealedTrackBody()["previousCheckId"] as? String, "ip-check-1")

        XCTAssertNil(try preciseCheck()["previousCheckId"], "the link is used once")
    }

    func test_stepUp_getVerifiedLocationTokenDoesNotUseOrEndTheLink() throws {
        try ipCheck("ip-check-1")

        permissions.mockLocationAuthorizationStatus = .authorizedWhenInUse
        var response = Self.response
        response["user"] = ["_id": "user-id", "location": ["coordinates": [-73.0, 40.0]]]
        helper.mockResponse = response
        let finished = expectation(description: "getVerifiedLocationToken completes")
        Radar.getVerifiedLocationToken { _, _ in finished.fulfill() }
        wait(for: [finished], timeout: 5)
        XCTAssertNil(try sealedTrackBody()["previousCheckId"])

        XCTAssertEqual(try preciseCheck()["previousCheckId"] as? String, "ip-check-1")
    }
}
