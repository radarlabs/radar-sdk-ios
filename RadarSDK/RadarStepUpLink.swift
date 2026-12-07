//
//  RadarStepUpLink.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation

// The Objective-C manager stores it for the host protocol, so it has an Objective-C name.
/// The IP-only check that asked for a precise check (step-up), with the values of that call. The next precise
/// trackVerified call sends `previousCheckId` only if it has the same user ID, reason, and transaction ID. This is kept
/// in memory only, so it does not survive an app restart.
@objc(RadarStepUpLink)
final class RadarStepUpLink: NSObject {
    let previousCheckId: String
    let userId: String?
    let reason: String?
    let transactionId: String?

    init(previousCheckId: String, userId: String?, reason: String?, transactionId: String?) {
        self.previousCheckId = previousCheckId
        self.userId = userId
        self.reason = reason
        self.transactionId = transactionId
    }

    /// Two nil values are equal.
    func matches(userId: String?, reason: String?, transactionId: String?) -> Bool {
        self.userId == userId && self.reason == reason && self.transactionId == transactionId
    }
}
