//
//  RadarTrackVerifiedManagerTests.swift
//  RadarSDK
//
//  Created by Alan Charles on 9/17/26.
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

// swiftlint:disable file_length

import CoreLocation
import Foundation
import XCTest

@testable import RadarSDK

private final class TrackVerifiedLocationManagerMock: RadarLocationManager {
    override func getLocationWith(
        _ desiredAccuracy: RadarTrackingOptionsDesiredAccuracy,
        completionHandler: RadarLocationCompletionHandler?
    ) {
        completionHandler?(
            .success,
            CLLocation(latitude: 40.0, longitude: -73.0),
            false
        )
    }
}

/// Answers `/v1/config` per verified host. A nil response is a non-Radar response, which makes `trackVerified`
/// fail over to the secondary host. Every other request fails with `errorServer`.
private final class ConfigByHostAPIHelperMock: MainQueueAPIHelperMock {
    var primaryConfig: [String: Any]?
    var secondaryConfig: [String: Any]?

    override func request(
        withMethod method: String,
        url: String,
        headers: [AnyHashable: Any]?,
        params: [AnyHashable: Any]?,
        sleep: Bool,
        logPayload: Bool,
        extendedTimeout: Bool,
        completionHandler: RadarAPICompletionHandler?
    ) {
        let response: [String: Any]?
        if url.hasPrefix("\(RadarSettings.verifiedHost)/v1/config") {
            response = primaryConfig
        } else if url.hasPrefix("\(RadarSettings.defaultVerifiedHostSecondary)/v1/config") {
            response = secondaryConfig
        } else {
            super.request(
                withMethod: method, url: url, headers: headers, params: params, sleep: sleep, logPayload: logPayload,
                extendedTimeout: extendedTimeout, completionHandler: completionHandler)
            return
        }
        completionHandler?(response == nil ? .errorServer : .success, response ?? [:], nil)
    }
}

extension RadarVerifiedHostOverrideTests {
    func test_trackVerifiedManager_forwardsRegisteredAppAttestKeyFromConfig() throws {
        let options = try collectionOptions(
            primaryConfig: ["meta": ["config": [:]], "nonce": "primary-nonce", "aak": "primary-key-id"]
        )

        XCTAssertEqual(options["nonce"] as? String, "primary-nonce")
        XCTAssertEqual(options["appAttestKeyId"] as? String, "primary-key-id")
    }

    func test_trackVerifiedManager_forwardsRegisteredAppAttestKeyFromSecondaryConfig() throws {
        let options = try collectionOptions(
            primaryConfig: nil,
            secondaryConfig: ["meta": ["config": [:]], "nonce": "secondary-nonce", "aak": "secondary-key-id"]
        )

        XCTAssertEqual(options["nonce"] as? String, "secondary-nonce")
        XCTAssertEqual(options["appAttestKeyId"] as? String, "secondary-key-id")
    }

    func test_trackVerifiedManager_omitsAppAttestKeyWhenConfigHasNone() throws {
        let options = try collectionOptions(primaryConfig: ["meta": ["config": [:]], "nonce": "primary-nonce"])

        XCTAssertEqual(options["nonce"] as? String, "primary-nonce")
        XCTAssertNil(options["appAttestKeyId"])
    }

    /// Runs `trackVerified` against the given config responses and returns the options passed to fraud collection.
    private func collectionOptions(
        primaryConfig: [String: Any]?, secondaryConfig: [String: Any]? = nil
    ) throws -> [String: Any] {
        let client = RadarAPIClient.sharedInstance()
        let originalHelper = client.apiHelper
        let originalAnonymous = RadarSettings.anonymousTrackingEnabled
        let buffer = RadarReplayBuffer.sharedInstance
        let originalReplays = buffer.mutableReplayBuffer
        defer {
            client.apiHelper = originalHelper
            RadarSettings.anonymousTrackingEnabled = originalAnonymous
            buffer.mutableReplayBuffer = originalReplays
        }
        RadarSettings.anonymousTrackingEnabled = false
        buffer.mutableReplayBuffer = []

        let helper = ConfigByHostAPIHelperMock()
        helper.primaryConfig = primaryConfig
        helper.secondaryConfig = secondaryConfig
        helper.mockStatus = .errorServer
        client.apiHelper = helper

        let instance = makeCollectedFraudInstance(result: ["payload": MockFraudEnvelope.payload])
        let manager = try makeVerificationManager(instance: instance)
        runVerificationManager(manager, expectedStatus: .errorServer)

        let options = instance.recordedOptions()
        XCTAssertEqual(options.count, 1)
        return try XCTUnwrap(options.first)
    }

    @MainActor
    func test_trackVerifiedManager_missingFraudSDKLogsPluginError() async throws {
        XCTAssertNil(NSClassFromString("RadarSDKFraud"))
        let client = RadarAPIClient.sharedInstance()
        let originalHelper = client.apiHelper
        let logger = RadarLogger.shared
        let originalDelegate = logger.delegate
        let originalLogLevel = logger.logLevelOverride
        defer {
            client.apiHelper = originalHelper
            logger.setDelegate(originalDelegate)
            logger.logLevelOverride = originalLogLevel
        }
        let delegate = MockRadarDelegate()
        logger.setDelegate(delegate)
        logger.logLevelOverride = .error
        let helper = MainQueueAPIHelperMock()
        helper.mockStatus = .success
        helper.mockResponse = ["meta": ["config": [:]]]
        client.apiHelper = helper
        let manager = try XCTUnwrap(ObjCVerificationManager.makeFresh())
        manager.instance.setValue(TrackVerifiedLocationManagerMock(), forKey: "trackVerifiedLocationManager")

        let status: RadarStatus = await withCheckedContinuation { continuation in
            let completion: @convention(block) (RadarStatus, RadarVerifiedLocationToken?) -> Void = { status, token in
                XCTAssertTrue(Thread.isMainThread)
                XCTAssertNil(token)
                continuation.resume(returning: status)
            }
            manager.instance.perform(
                NSSelectorFromString("trackVerifiedWithCompletionHandler:"),
                with: completion as AnyObject
            )
        }
        XCTAssertEqual(status, .errorPlugin)
        await logger.awaitPendingLogs()
        XCTAssertTrue(
            delegate.messages.contains {
                $0.contains("A compatible Radar Fraud SDK is required for verified requests.")
            }
        )
        XCTAssertEqual(helper.lastMethod, "GET")
        XCTAssertTrue(helper.lastUrl?.contains("/v1/config?") == true)
    }

    func test_trackVerifiedManager_collectionFailureReportsErrorWithoutSendingTrack() throws {
        try assertManagerRejectsPayload(result: ["error": "encryption failed"])
    }

    func test_trackVerifiedManager_missingOrEmptyPayloadDoesNotSendTrack() throws {
        let results: [[String: Any]?] = [nil, [:], ["payload": ""], ["error": "failed", "payload": "must-not-send"]]
        for result in results {
            try assertManagerRejectsPayload(result: result)
        }
    }

    func test_trackVerifiedManager_anonymousRequestDoesNotSendTrack() throws {
        try assertManagerRejectsPayload(result: ["preparedPayload": MockPreparedFraudPayloadInstance(result: ["payload": "encrypted-envelope"])], anonymous: true)
    }

    private func assertManagerRejectsPayload(result: [String: Any]?, anonymous: Bool = false) throws {
        let client = RadarAPIClient.sharedInstance()
        let originalHelper = client.apiHelper
        let originalAnonymous = RadarSettings.anonymousTrackingEnabled
        let originalReplayCount = RadarReplayBuffer.sharedInstance.mutableReplayBuffer.count
        defer {
            client.apiHelper = originalHelper
            RadarSettings.anonymousTrackingEnabled = originalAnonymous
        }
        RadarSettings.anonymousTrackingEnabled = anonymous

        let helper = MainQueueAPIHelperMock()
        helper.mockStatus = .success
        helper.mockResponse = [
            "meta": ["config": [:]],
            "nonce": "manager-test-nonce",
        ]
        client.apiHelper = helper

        let instance = MockCollectingFraudInstance(result: result)
        let manager = try makeVerificationManager(instance: instance)

        let delegateHolder = RadarDelegateHolder.sharedInstance()
        let originalDelegate = delegateHolder.delegate
        let delegate = VerifiedFailureDelegate()
        delegateHolder.delegate = delegate
        defer { delegateHolder.delegate = originalDelegate }

        let expectedStatus: RadarStatus = anonymous ? .errorUnknown : .errorBadRequest
        runVerificationManager(manager, expectedStatus: expectedStatus)

        let options = instance.recordedOptions()
        XCTAssertEqual(options.count, 1)
        XCTAssertEqual(options.first?["nonce"] as? String, "manager-test-nonce")
        XCTAssertNil(options.first?["canonicalRoute"])

        XCTAssertEqual(delegate.recordedStatuses, [expectedStatus])
        XCTAssertEqual(helper.lastMethod, "GET")
        XCTAssertTrue(helper.lastUrl?.contains("/v1/config?") == true)
        XCTAssertEqual(RadarReplayBuffer.sharedInstance.mutableReplayBuffer.count, originalReplayCount)
    }

    func test_trackVerifiedManager_collectionSuccessForwardsPayloadAndContext() throws {
        let client = RadarAPIClient.sharedInstance()
        let originalHelper = client.apiHelper
        let originalAnonymous = RadarSettings.anonymousTrackingEnabled
        let originalProduct = RadarSettings.product
        let buffer = RadarReplayBuffer.sharedInstance
        let originalReplays = buffer.mutableReplayBuffer
        defer {
            client.apiHelper = originalHelper
            RadarSettings.anonymousTrackingEnabled = originalAnonymous
            RadarSettings.product = originalProduct
            buffer.mutableReplayBuffer = originalReplays
        }
        RadarSettings.anonymousTrackingEnabled = false
        RadarSettings.product = "manager-test-product"
        buffer.mutableReplayBuffer = []

        let helper = MainQueueAPIHelperMock()
        helper.mockStatus = .success
        helper.mockResponse = [
            "meta": ["config": [:]],
            "nonce": "manager-test-nonce",
        ]
        let trackURL = "\(RadarSettings.verifiedHost)/v1/track"
        helper.setMockStatus(.errorServer, forMethod: trackURL)
        client.apiHelper = helper

        let instance = makeCollectedFraudInstance(result: ["payload": MockFraudEnvelope.payload])
        let manager = try makeVerificationManager(instance: instance)
        manager.instance.setValue("111 5th Ave, NY", forKey: "expectedAddress")
        // Collection succeeds; the mocked track endpoint returns an error.
        runVerificationManager(manager, expectedStatus: .errorServer)

        XCTAssertEqual(helper.lastMethod, "POST")
        XCTAssertEqual(helper.lastUrl, trackURL)
        let sentBody = try XCTUnwrap(helper.lastParams as? [String: Any])
        XCTAssertEqual(Set(sentBody.keys), MockFraudEnvelope.fieldNames)
        XCTAssertEqual(sentBody["ct"] as? String, "mock-ct")

        try assertMatchingEncryptionContext(instance: instance, helper: helper)
    }

    private func makeVerificationManager(instance: MockCollectingFraudInstance) throws -> ObjCVerificationManager {
        let fraudSDK = try XCTUnwrap(RadarSDKFraud(instance: instance))
        let manager = try XCTUnwrap(ObjCVerificationManager.makeFresh())
        manager.instance.setValue(
            TrackVerifiedLocationManagerMock(),
            forKey: "trackVerifiedLocationManager"
        )

        let factory: @convention(block) ([String: Any]) -> NSObject = { options in
            RadarTrackVerifiedRequestPreparer(fraudSDK: fraudSDK, options: options)
        }
        manager.instance.setValue(factory as AnyObject, forKey: "trackVerifiedPayloadFactory")
        return manager
    }

    private func runVerificationManager(_ manager: ObjCVerificationManager, expectedStatus: RadarStatus) {
        let finished = expectation(description: "Verification manager completes")
        finished.assertForOverFulfill = true
        let completion: @convention(block) (RadarStatus, RadarVerifiedLocationToken?) -> Void = { status, token in
            XCTAssertTrue(Thread.isMainThread)
            XCTAssertEqual(status, expectedStatus)
            XCTAssertNil(token)
            finished.fulfill()
        }
        manager.instance.perform(
            NSSelectorFromString("trackVerifiedWithCompletionHandler:"),
            with: completion as AnyObject
        )
        wait(for: [finished], timeout: 5)
    }

    private func assertMatchingEncryptionContext(
        instance: MockCollectingFraudInstance,
        helper: MainQueueAPIHelperMock
    ) throws {
        let recordedOptions = instance.recordedOptions()
        XCTAssertEqual(recordedOptions.count, 1)
        let prepared = try XCTUnwrap(instance.result?["preparedPayload"] as? MockPreparedFraudPayloadInstance)
        let context = try XCTUnwrap(prepared.capturedOptions.first)
        XCTAssertEqual(context["method"] as? String, "POST")
        XCTAssertEqual(context["canonicalRoute"] as? String, "/v1/track")
        XCTAssertEqual(recordedOptions.first?["nonce"] as? String, "manager-test-nonce")
        XCTAssertEqual(context["product"] as? String, "manager-test-product")
        XCTAssertEqual(context["origin"] as? String, Bundle.main.bundleIdentifier)

        let coreBody = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(context["body"] as? Data)) as? [String: Any]
        )
        XCTAssertNotNil(coreBody["installId"] as? String)
        XCTAssertEqual(coreBody["latitude"] as? Double, 40.0)
        XCTAssertEqual(coreBody["longitude"] as? Double, -73.0)
        XCTAssertEqual(coreBody["expectedAddress"] as? String, "111 5th Ave, NY")
        XCTAssertNil(coreBody["fraudPayload"])
        XCTAssertNil(context["installId"])

        let headers = try XCTUnwrap(helper.lastHeaders)
        XCTAssertNotNil(headers["Authorization"])
        XCTAssertNotNil(headers["X-Radar-SDK-Version"])
        XCTAssertNil(headers["Origin"])
        XCTAssertEqual(headers["X-Radar-Mobile-Origin"] as? String, Bundle.main.bundleIdentifier)

        for (field, header) in [
            ("authorization", "Authorization"),
            ("product", "X-Radar-Product"),
            ("sdkVersion", "X-Radar-SDK-Version"),
            ("origin", "X-Radar-Mobile-Origin"),
        ] {
            XCTAssertEqual(context[field] as? String, headers[header] as? String)
        }
    }
}

extension RadarVerifiedHostOverrideTests {
    func test_trackVerifiedOptions_defaultsMatchTheExistingDefaults() {
        let options = RadarTrackVerifiedOptions()

        XCTAssertFalse(options.beacons)
        XCTAssertEqual(options.desiredAccuracy, .medium)
        XCTAssertNil(options.reason)
        XCTAssertNil(options.transactionId)

        options.beacons = true
        options.desiredAccuracy = .high
        options.reason = "reason"
        options.transactionId = "transaction"
        XCTAssertEqual(options.value(forKey: "beacons") as? Bool, true)
        XCTAssertEqual(
            (options.value(forKey: "desiredAccuracy") as? NSNumber)?.intValue,
            RadarTrackingOptionsDesiredAccuracy.high.rawValue
        )
        XCTAssertEqual(options.value(forKey: "reason") as? String, "reason")
        XCTAssertEqual(options.value(forKey: "transactionId") as? String, "transaction")
    }

    func test_trackVerifiedOptions_forwardsReasonAndTransactionId() throws {
        let client = RadarAPIClient.sharedInstance()
        let originalHelper = client.apiHelper
        let originalAnonymous = RadarSettings.anonymousTrackingEnabled
        let buffer = RadarReplayBuffer.sharedInstance
        let originalReplays = buffer.mutableReplayBuffer
        let manager = try XCTUnwrap(ObjCVerificationManager.shared)
        defer {
            client.apiHelper = originalHelper
            RadarSettings.anonymousTrackingEnabled = originalAnonymous
            buffer.mutableReplayBuffer = originalReplays
            manager.instance.setValue(nil, forKey: "trackVerifiedLocationManager")
            manager.instance.setValue(nil, forKey: "trackVerifiedPayloadFactory")
        }
        RadarSettings.anonymousTrackingEnabled = false
        buffer.mutableReplayBuffer = []

        let helper = MainQueueAPIHelperMock()
        helper.mockStatus = .success
        helper.mockResponse = ["meta": ["config": [:]]]
        let trackURL = "\(RadarSettings.verifiedHost)/v1/track"
        helper.setMockStatus(.errorServer, forMethod: trackURL)
        client.apiHelper = helper

        let instance = makeCollectedFraudInstance(result: ["payload": MockFraudEnvelope.payload])
        let fraudSDK = try XCTUnwrap(RadarSDKFraud(instance: instance))
        manager.instance.setValue(TrackVerifiedLocationManagerMock(), forKey: "trackVerifiedLocationManager")
        let factory: @convention(block) ([String: Any]) -> NSObject = { options in
            RadarTrackVerifiedRequestPreparer(fraudSDK: fraudSDK, options: options)
        }
        manager.instance.setValue(factory as AnyObject, forKey: "trackVerifiedPayloadFactory")

        let options = RadarTrackVerifiedOptions()
        options.reason = "options reason"
        options.transactionId = "options-tx"

        let finished = expectation(description: "trackVerified(options:) completes")
        Radar.trackVerified(options: options) { status, token in
            XCTAssertEqual(status, .errorServer)
            XCTAssertNil(token)
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)

        XCTAssertEqual(helper.lastUrl, trackURL)
        let prepared = try XCTUnwrap(instance.result?["preparedPayload"] as? MockPreparedFraudPayloadInstance)
        let context = try XCTUnwrap(prepared.capturedOptions.first)
        let coreBody = try XCTUnwrap(
            JSONSerialization.jsonObject(with: try XCTUnwrap(context["body"] as? Data)) as? [String: Any]
        )
        XCTAssertEqual(coreBody["reason"] as? String, "options reason")
        XCTAssertEqual(coreBody["transactionId"] as? String, "options-tx")
    }
}
