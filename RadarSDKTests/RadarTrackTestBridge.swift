//
//  RadarTrackTestBridge.swift
//  RadarSDKTests
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import CoreLocation

@testable import RadarSDK

/// Hands the caller's completion handler to the API client, which calls it once.
private final class TrackCompletion: @unchecked Sendable {
    let invoke: RadarTrackAPICompletionHandler
    init(_ invoke: @escaping RadarTrackAPICompletionHandler) { self.invoke = invoke }
}

/// Sends a track request straight to `RadarAPIClient`, skipping location and fraud collection. A nil location
/// sends an IP-only verified check, and `verified` is ignored.
enum RadarTrackTestBridge {
    static func track(
        withPreparedPayload payload: NSObject?,
        verified: Bool,
        secondary: Bool,
        location: CLLocation? = CLLocation(latitude: 40.0, longitude: -73.0),
        reason: String? = nil,
        completion: @escaping RadarTrackAPICompletionHandler
    ) {
        let callback = TrackCompletion(completion)
        let client = RadarAPIClient.sharedInstance()
        let context = RadarVerifiedTrackContext()
        context.preparedFraudPayload = payload as? RadarPreparedFraudPayloadWrapper
        context.reason = reason
        context.useSecondaryVerifiedHost = secondary
        guard let location else {
            client.trackIP(
                withStopped: false,
                foreground: true,
                verifiedContext: context,
                completionHandler: { callback.invoke($0, $1, $2, $3, $4, $5, $6) }
            )
            return
        }
        client.track(
            with: location,
            stopped: false,
            foreground: true,
            source: .foregroundLocation,
            replayed: false,
            beacons: nil,
            indoorLocation: nil,
            verifiedContext: verified ? context : nil,
            completionHandler: { callback.invoke($0, $1, $2, $3, $4, $5, $6) }
        )
    }
}
