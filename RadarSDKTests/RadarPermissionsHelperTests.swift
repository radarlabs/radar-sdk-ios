//
//  RadarPermissionsHelperTests.swift
//  RadarSDKTests
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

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
