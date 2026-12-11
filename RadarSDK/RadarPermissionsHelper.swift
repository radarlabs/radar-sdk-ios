//
//  RadarPermissionsHelper.swift
//  RadarSDK
//
//  Created by Alan Charles on 7/13/26.
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import CoreLocation
import Foundation

// `RadarPermissionsHelper.h` redeclares this for Objective-C, which can't see internal Swift protocols.
// Keep the two in sync.
protocol RadarPermissionsHelping: Sendable {
    func locationAuthorizationStatus() -> CLAuthorizationStatus
    // Asks Core Location every time, unlike `locationAuthorizationStatus()`, which can return the cached status.
    func currentLocationAuthorizationStatus() -> CLAuthorizationStatus
    func locationAccuracyAuthorization() -> CLAccuracyAuthorization
    func isRangingAvailable() -> Bool
}

// Mock `RadarPermissionsHelping` instead of subclassing this: it's `final`, and a `final` class's
// `super.init()` dispatches on the dynamic type, so a subclass's init would recurse forever.
@objc(RadarPermissionsHelper) @objcMembers
final class RadarPermissionsHelperSwift: NSObject, RadarPermissionsHelping, Sendable {
    // Reads the status `locationManager:didChangeAuthorizationStatus:` caches, instead of
    // `CLLocationManager.authorizationStatus()`, a synchronous call into Core Location that can block
    // the main thread. Core Location reports the status when the manager is created on every launch and
    // whenever it changes. Until it has reported one, the cache is `.notDetermined`, so ask directly.
    func locationAuthorizationStatus() -> CLAuthorizationStatus {
        let cachedStatus = RadarState.shared.locationAuthorizationStatus
        return cachedStatus != .notDetermined ? cachedStatus : CLLocationManager.authorizationStatus()
    }

    func isRangingAvailable() -> Bool {
        CLLocationManager.isRangingAvailable()
    }

    // Asks Core Location every time, unlike `locationAuthorizationStatus()`, which can return the cached status.
    func currentLocationAuthorizationStatus() -> CLAuthorizationStatus {
        RadarUtils.authorizationStatus
    }

    func locationAccuracyAuthorization() -> CLAccuracyAuthorization {
        RadarUtils.accuracyAuthorization
    }
}
