//
//  RadarPermissionsHelperMock.swift
//  RadarSDKTests
//
//  Copyright © 2020 Radar Labs, Inc. All rights reserved.
//

import CoreLocation

@testable import RadarSDK

/// Reports `mockLocationAuthorizationStatus` instead of the device's authorization status.
final class RadarPermissionsHelperMock: RadarPermissionsHelper {
    var mockLocationAuthorizationStatus: CLAuthorizationStatus = .notDetermined

    override func locationAuthorizationStatus() -> CLAuthorizationStatus {
        mockLocationAuthorizationStatus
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
