//
//  RadarTestObserver.swift
//  RadarSDKTests
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation
import XCTest

@testable import RadarSDK

/// The test bundle's principal class. XCTest creates it before any test runs.
@objc(RadarTestObserver)
final class RadarTestObserver: NSObject {
    override init() {
        super.init()
        // The shared client paces tracks one second apart. Tests send many tracks in a row and can't wait for that.
        // The queue is a private property of the Objective-C client, so set it by key.
        RadarAPIClient.sharedInstance().setValue(RadarTrackQueue(cooldownNanos: 0), forKey: "trackQueue")
    }
}
