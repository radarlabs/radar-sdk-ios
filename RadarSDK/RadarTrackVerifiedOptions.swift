//
//  RadarTrackVerifiedOptions.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation

/// Options for `Radar.trackVerified(options:completionHandler:)`.
@objc(RadarTrackVerifiedOptions)
@objcMembers
public class RadarTrackVerifiedOptions: NSObject {
    /// A boolean indicating whether to range beacons. Default `false`. Ignored in an IP-only check.
    public var beacons: Bool = false

    /// The desired accuracy. Default `.medium`. Ignored in an IP-only check.
    public var desiredAccuracy: RadarTrackingOptionsDesiredAccuracy = .medium

    /// An optional reason, displayed in the dashboard and reports.
    public var reason: String?

    /// An optional transaction ID, displayed in the dashboard and reports.
    public var transactionId: String?

    /// The level of check to run. Default `.precise`, which always uses the device location. `.ip` uses the
    /// device location when the app already has location permission; otherwise it runs an IP-only check, with no
    /// location request and no permission prompt. An IP-only check ignores `beacons` and `desiredAccuracy`.
    /// The token's `verificationLevel` tells which check ran.
    /// `.unknown` runs a precise check.
    public var verificationLevel: RadarVerificationLevel = .precise

    public override init() {
        super.init()
    }
}
