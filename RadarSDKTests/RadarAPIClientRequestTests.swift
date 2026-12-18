//
//  RadarAPIClientRequestTests.swift
//  RadarSDKTests
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import Foundation
import Testing
import UserNotifications

@testable import RadarSDK

extension RadarSerializedTests {
    /// The requests `RadarAPIClient` builds. The client moved from Objective-C to Swift, and these lock the bodies and
    /// query strings it sends.
    @MainActor
    @Suite(.serialized)
    struct RadarAPIClientRequestTests {
        private let fixture = RadarSDKTestFixture()
        private var lastUrl: String { fixture.apiHelperMock.lastUrl ?? "" }

        init() {
            RadarSettings.anonymousTrackingEnabled = false
        }

        private func builder(
            location: CLLocation?,
            verifiedContext: RadarVerifiedContext? = nil
        ) -> RadarTrackRequestBuilder {
            RadarTrackRequestBuilder(
                location: location, stopped: false, foreground: true, source: .foregroundLocation, replayed: false,
                beacons: nil, indoorLocation: nil, verifiedContext: verifiedContext,
                permissionsHelper: fixture.permissionsHelperMock)
        }

        // MARK: - Track body

        @Test("a track with a location sends the location and no verification level")
        func trackWithLocation() {
            let location = CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: 40.7, longitude: -73.9), altitude: 0,
                horizontalAccuracy: 0, verticalAccuracy: -1, timestamp: Date())

            let request = builder(location: location).build()

            #expect(request.params["latitude"] as? Double == 40.7)
            #expect(request.params["longitude"] as? Double == -73.9)
            // A horizontal accuracy of 0 or less is sent as 1.
            #expect(request.params["accuracy"] as? Double == 1)
            #expect(request.params["verificationLevel"] == nil)
            #expect(request.params["verified"] as? Bool == false)
            #expect(request.params["sessionId"] as? String == RadarSettings.sessionId)
            #expect(request.sessionId == RadarSettings.sessionId)
        }

        @Test("an IP-only check sends no location and asks for the ip verification level")
        func ipOnlyCheck() {
            let context = RadarVerifiedContext()
            context.reason = "login"
            context.transactionId = "transaction"

            let request = builder(location: nil, verifiedContext: context).build()

            #expect(request.params["verificationLevel"] as? String == "ip")
            #expect(request.params["latitude"] == nil)
            #expect(request.params["locationMs"] == nil)
            #expect(request.params["locationMetadata"] == nil)
            #expect(request.params["verified"] as? Bool == true)
            #expect(request.params["reason"] as? String == "login")
            #expect(request.params["transactionId"] as? String == "transaction")
            #expect(request.params["expectedCountryCode"] == nil)
        }

        @Test("an anonymous track sends no user and no session")
        func anonymousTrack() {
            RadarSettings.anonymousTrackingEnabled = true
            defer { RadarSettings.anonymousTrackingEnabled = false }

            let request = builder(location: RadarSDKTestResources.manhattanLocation()).build()

            #expect(request.anonymous)
            #expect(request.params["deviceId"] as? String == "anonymous")
            #expect(request.params["sessionId"] == nil)
            #expect(request.params["userId"] == nil)
            #expect(request.sessionId == nil)
        }

        @Test("a track uses the helper on the client that started it")
        func trackUsesInjectedHelper() async {
            let client = RadarAPIClient()
            let helper = MainQueueAPIHelperMock()
            helper.mockStatus = .errorNetwork
            client.apiHelper = helper
            client.permissionsHelper = fixture.permissionsHelperMock

            let status = await awaitCompletion { resume in
                client.trackIP(
                    withStopped: false, foreground: true, verifiedContext: RadarVerifiedContext(), traceSpan: nil
                ) { status, _, _, _, _, _, _ in
                    resume(status)
                }
            }

            #expect(status == .errorNetwork)
            #expect(helper.lastUrl?.hasSuffix("/v1/track") == true)
            #expect(fixture.apiHelperMock.lastUrl == nil)
        }

        @Test("callback and async requests share headers but keep their platform values")
        func requestHeaders() async throws {
            let key = "prj_test_pk_headers"
            let callback = RadarAPIClient.headers(publishableKey: key)
            let headers = try await RadarAPIHelper().addRadarHeaders(["Custom": "value"], publishableKey: key)

            #expect(headers["Custom"] == "value")
            #expect(headers["Authorization"] == key)
            #expect(headers["X-Radar-Device-OS"] == RadarUtils.deviceOSVersion)
            #expect(callback["X-Radar-Device-OS"] == RadarAPIClient.objc?.deviceOS())
            #expect(headers["X-Radar-X-Platform-SDK-Type"] == nil)
            #expect(callback["X-Radar-X-Platform-SDK-Type"] != nil)
            for name in ["Authorization", "Content-Type", "X-Radar-Config", "X-Radar-SDK-Version", "X-Radar-Device-Model"] {
                #expect(callback[name] == headers[name])
            }
        }

        // MARK: - Query strings

        @Test("searchPlaces caps the limit and quotes chain metadata")
        func searchPlacesQuery() {
            RadarAPIClient.shared.searchPlaces(
                near: CLLocation(latitude: 40, longitude: -73), radius: 1000, chains: ["chain"],
                chainMetadata: ["orderActive": "true"], categories: nil, groups: nil, countryCodes: ["US", "CA"],
                limit: 500
            ) { _, _, _ in }

            #expect(lastUrl.contains("/v1/search/places?near=40.000000,-73.000000&radius=1000&limit=100&chains=chain"))
            #expect(lastUrl.contains("&country=US,CA"))
            #expect(lastUrl.contains("&chainMetadata%5BorderActive%5D=%22true%22"))
        }

        @Test("getDistance sends each mode in a fixed order")
        func distanceQuery() {
            RadarAPIClient.shared.getDistance(
                origin: CLLocation(latitude: 40, longitude: -73), destination: CLLocation(latitude: 41, longitude: -74),
                modes: [.car, .foot], units: .metric, geometryPoints: 1
            ) { _, _, _ in }

            #expect(lastUrl.hasSuffix("&modes=foot,car&units=metric&geometry=linestring"))
        }

        @Test("getMatrix joins the coordinates with a pipe")
        func matrixQuery() {
            RadarAPIClient.shared.getMatrix(
                origins: [CLLocation(latitude: 40, longitude: -73), CLLocation(latitude: 41, longitude: -74)],
                destinations: [CLLocation(latitude: 42, longitude: -75)], mode: .truck, units: .imperial
            ) { _, _, _ in }

            #expect(
                lastUrl.hasSuffix(
                    "/v1/route/matrix?origins=40.000000,-73.000000%7C41.000000,-74.000000"
                        + "&destinations=42.000000,-75.000000&mode=truck&units=imperial"))
        }

        @Test("autocomplete sends no limit when the limit is 0")
        func autocompleteWithoutLimit() {
            RadarAPIClient.shared.autocomplete(
                query: "123 Main", near: nil, layers: ["address"], limit: 0, country: nil
            ) { _, _, _ in }

            #expect(lastUrl.hasSuffix("/v1/search/autocomplete?query=123%20Main&layers=address"))
        }

        @Test("getContext doesn't percent-encode its URL")
        func contextQuery() {
            RadarAPIClient.shared.getContext(location: CLLocation(latitude: 40, longitude: -73)) { _, _, _ in }

            #expect(lastUrl.hasSuffix("/v1/context?coordinates=40.000000,-73.000000"))
        }

        @Test("updateTripLeg rejects a nil trip ID without a request")
        func updateTripLegWithoutTripId() async {
            let status = await awaitCompletion { resume in
                RadarAPIClient.shared.updateTripLeg(tripId: nil, legId: "leg", status: .arrived) { status, _, _, _ in
                    resume(status)
                }
            }

            #expect(status == .errorBadRequest)
            #expect(fixture.apiHelperMock.lastUrl == nil)
        }

        @Test("a numeric campaign ID does not block a notification conversion")
        func numericCampaignId() {
            let content = UNMutableNotificationContent()
            content.userInfo = ["campaignId": 42]
            Radar.logConversion(request: UNNotificationRequest(identifier: "test", content: content, trigger: nil))

            let params = fixture.apiHelperMock.lastParams ?? [:]
            #expect(lastUrl.hasSuffix("/v1/events"))
            #expect(params["campaign"] == nil)
            #expect((params["metadata"] as? [AnyHashable: Any])?["campaignId"] as? Int == 42)
        }

        @Test("sendEvent sends the event type, metadata, and campaign")
        func sendEventBody() {
            RadarAPIClient.shared.sendEvent(
                "purchase", withMetadata: ["total": 10], withCampaign: "spring"
            ) { _, _, _ in }

            let params = fixture.apiHelperMock.lastParams ?? [:]
            #expect(lastUrl.hasSuffix("/v1/events"))
            #expect(params["type"] as? String == "purchase")
            #expect((params["metadata"] as? [AnyHashable: Any])?["total"] as? Int == 10)
            #expect(params["campaign"] as? String == "spring")
        }
    }
}
