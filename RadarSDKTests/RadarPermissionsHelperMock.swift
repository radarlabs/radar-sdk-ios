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

// The Swift location manager reads `RadarLocationManagerSwift.permissionsHelper`, not the Objective-C
// manager's helper. Test fixtures set both to the same mock, so the Swift path (the default) and the
// Objective-C path see the same status. Tests set the mock on the main actor before the SDK reads it.
extension RadarPermissionsHelperMock: RadarPermissionsHelping, @unchecked Sendable {
    func isRangingAvailable() -> Bool {
        CLLocationManager.isRangingAvailable()
    }
}
