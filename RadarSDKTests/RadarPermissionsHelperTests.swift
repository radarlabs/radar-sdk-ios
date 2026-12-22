//
//  RadarPermissionsHelperTests.swift
//  RadarSDKTests
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import CoreBluetooth
import CoreLocation
import Foundation
import Testing

@testable import RadarSDK

extension RadarSerializedTests {
    @Suite(.serialized)
    struct RadarPermissionsHelperTests {

        private func withCachedStatus(_ status: CLAuthorizationStatus, _ body: () -> Void) {
            let state = RadarState.shared
            let originalStatus = state.locationAuthorizationStatus
            defer { state.locationAuthorizationStatus = originalStatus }
            state.locationAuthorizationStatus = status

            body()
        }

        @Test func bluetoothAuthorizationValues() {
            #expect(RadarPermissionsHelperSwift.bluetoothAuthorization(for: .allowedAlways) == true)
            #expect(RadarPermissionsHelperSwift.bluetoothAuthorization(for: .denied) == false)
            #expect(RadarPermissionsHelperSwift.bluetoothAuthorization(for: .restricted) == false)
            #expect(RadarPermissionsHelperSwift.bluetoothAuthorization(for: .notDetermined) == nil)
        }

        @Test func bluetoothRequestValuesMatchAcrossClients() {
            let value = RadarPermissionsHelperSwift.bluetoothAuthorization(for: CBManager.authorization)
            #expect(RadarPermissionsHelper().bluetoothAuthorization == value)
            #expect(RadarPermissionsHelper.bluetoothAuthorizationQueryValue(value) == value.map { String($0.boolValue) })
        }

        @Test(arguments: [true, false, nil] as [Bool?])
        @MainActor
        func objectiveCRequestsReportBluetoothPermission(granted: Bool?) async throws {
            let state = TrackVerifiedTestState.install()
            defer { state.restore() }
            RadarSettings.publishableKey = "prj_test_pk_radar_sdk_ios"
            RadarSettings.anonymousTrackingEnabled = false
            let client = RadarAPIClient.sharedInstance()
            let permissions = RadarPermissionsHelperMock()
            permissions.bluetoothAuthorization = granted.map { NSNumber(value: $0) }
            client.permissionsHelper = permissions
            let helper = RadarAPIHelperMock()
            client.apiHelper = helper

            await awaitCompletion { resume in
                client.getConfigForUsage("initialize", verified: false) { _, _ in resume(()) }
            }
            let config = try #require(URLComponents(string: helper.lastUrl ?? ""))
            #expect(config.path == "/v1/config")
            let items = try #require(config.queryItems).filter { $0.name == "bluetoothAuthorization" }
            let expected = granted.map { [URLQueryItem(name: "bluetoothAuthorization", value: String($0))] } ?? []
            #expect(items == expected)

            await awaitCompletion { resume in
                client.track(
                    with: CLLocation(latitude: 40, longitude: -73), stopped: false, foreground: true,
                    source: .foregroundLocation, replayed: false, beacons: nil, indoorLocation: nil
                ) { _, _, _, _, _, _, _ in resume(()) }
            }
            #expect(URL(string: helper.lastUrl ?? "")?.path == "/v1/track")
            let params = try #require(helper.lastParams)
            if let granted {
                let value = try #require(params["bluetoothAuthorization"])
                let json = try JSONSerialization.data(withJSONObject: value, options: .fragmentsAllowed)
                #expect(String(data: json, encoding: .utf8) == String(granted))
            } else {
                #expect(params["bluetoothAuthorization"] == nil)
            }
        }

        @Test(arguments: [true, false, nil] as [Bool?])
        func swiftConfigReportsBluetoothPermission(granted: Bool?) async throws {
            let originalKey = RadarSettings.publishableKey
            defer { RadarSettings.publishableKey = originalKey }
            RadarSettings.publishableKey = "prj_test_pk_radar_sdk_ios"
            let session = MockURLSession()
            session.on(
                { request in
                    guard let url = request.url, url.path == "/v1/config",
                        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
                    else { return false }
                    let values = items.filter { $0.name == "bluetoothAuthorization" }
                    let expected = granted.map { [URLQueryItem(name: "bluetoothAuthorization", value: String($0))] } ?? []
                    return values == expected && items.contains(URLQueryItem(name: "usage", value: "initialize"))
                },
                ["meta": ["code": 200]], statusCode: 200
            )
            let permissions = RadarPermissionsHelperMock()
            permissions.bluetoothAuthorization = granted.map { NSNumber(value: $0) }
            let client = RadarAPIClient(apiHelper: RadarAPIHelper(session: session), permissionsHelper: permissions)
            _ = try await client.getConfig(usage: "initialize", host: .defaultHost)
        }

        @Test("The Swift class is the Objective-C RadarPermissionsHelper class")
        func swiftClassBacksObjectiveCClass() {
            #expect(NSStringFromClass(RadarPermissionsHelperSwift.self) == "RadarPermissionsHelper")
            #expect((RadarPermissionsHelper() as AnyObject) is RadarPermissionsHelperSwift)
        }

        @Test(
            "Objective-C callers can send every selector RadarPermissionsHelper.h declares",
            arguments: [
                "locationAuthorizationStatus",
                "currentLocationAuthorizationStatus",
                "locationAccuracyAuthorization",
                "isRangingAvailable",
                "bluetoothAuthorization",
            ]
        )
        func respondsToHeaderSelectors(selector: String) {
            #expect(RadarPermissionsHelper().responds(to: NSSelectorFromString(selector)))
        }

        @Test(
            "The helpers return the cached status",
            arguments: [CLAuthorizationStatus.authorizedAlways, .authorizedWhenInUse, .denied, .restricted]
        )
        func helpersReturnCachedStatus(status: CLAuthorizationStatus) {
            withCachedStatus(status) {
                #expect(RadarPermissionsHelperSwift().locationAuthorizationStatus() == status)
                #expect(RadarPermissionsHelper().locationAuthorizationStatus() == status)
            }
        }

        @Test("The helpers ask Core Location before a status is cached")
        func helpersAskCoreLocationBeforeStatusIsCached() {
            withCachedStatus(.notDetermined) {
                let status = CLLocationManager.authorizationStatus()
                #expect(RadarPermissionsHelperSwift().locationAuthorizationStatus() == status)
                #expect(RadarPermissionsHelper().locationAuthorizationStatus() == status)
            }
        }

        @Test("The current status asks Core Location instead of reading the cache")
        func currentStatusIgnoresCache() {
            let status = CLLocationManager().authorizationStatus
            // Cache a status that differs from the device's, so a cached read would fail.
            let cachedStatus: CLAuthorizationStatus = status == .restricted ? .denied : .restricted
            withCachedStatus(cachedStatus) {
                #expect(RadarPermissionsHelperSwift().currentLocationAuthorizationStatus() == status)
                #expect(RadarPermissionsHelper().currentLocationAuthorizationStatus() == status)
            }
        }

        @Test("The accuracy authorization comes from Core Location")
        func accuracyAuthorizationComesFromCoreLocation() {
            let accuracy = CLLocationManager().accuracyAuthorization
            #expect(RadarPermissionsHelperSwift().locationAccuracyAuthorization() == accuracy)
            #expect(RadarPermissionsHelper().locationAccuracyAuthorization() == accuracy)
        }

        @Test("Ranging availability comes from Core Location")
        func rangingAvailabilityComesFromCoreLocation() {
            #expect(RadarPermissionsHelperSwift().isRangingAvailable() == CLLocationManager.isRangingAvailable())
        }
    }
}
