//
//  RadarPermissionsHelperMock.swift
//  RadarSDKTests
//
//  Copyright © 2020 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import Foundation

@testable import RadarSDK

/// Reports the mock values instead of the device's authorization status and accuracy. Conforms to both
/// protocols so it can replace the helper in Swift and in Objective-C (`RadarLocationManager`, `RadarAPIClient`).
final class RadarPermissionsHelperMock: NSObject, RadarPermissionsHelping, RadarObjCPermissionsHelping,
    @unchecked Sendable
{
    var bluetoothAuthorization: NSNumber?
    var mockLocationAuthorizationStatus: CLAuthorizationStatus = .notDetermined
    var mockLocationAccuracyAuthorization: CLAccuracyAuthorization = .fullAccuracy

    func locationAuthorizationStatus() -> CLAuthorizationStatus {
        mockLocationAuthorizationStatus
    }

    func currentLocationAuthorizationStatus() -> CLAuthorizationStatus {
        mockLocationAuthorizationStatus
    }

    func locationAccuracyAuthorization() -> CLAccuracyAuthorization {
        mockLocationAccuracyAuthorization
    }

    func isRangingAvailable() -> Bool {
        CLLocationManager.isRangingAvailable()
    }
}
