//
//  RadarPermissionsHelperMock.swift
//  RadarSDKTests
//
//  Copyright © 2020 Radar Labs, Inc. All rights reserved.
//

import CoreLocation

@testable import RadarSDK

/// Reports the mock values instead of the device's authorization status and accuracy.
final class RadarPermissionsHelperMock: RadarPermissionsHelper {
    var mockLocationAuthorizationStatus: CLAuthorizationStatus = .notDetermined
    var mockLocationAccuracyAuthorization: CLAccuracyAuthorization = .fullAccuracy

    override func locationAuthorizationStatus() -> CLAuthorizationStatus {
        mockLocationAuthorizationStatus
    }

    override func currentLocationAuthorizationStatus() -> CLAuthorizationStatus {
        mockLocationAuthorizationStatus
    }

    override func locationAccuracyAuthorization() -> CLAccuracyAuthorization {
        mockLocationAccuracyAuthorization
    }
}
