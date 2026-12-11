//
//  RadarTrackVerifiedRequestPreparer.swift
//  RadarSDK
//
//  Created by Alan Charles on 9/10/26.
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation

@objc(RadarTrackVerifiedRequestPreparer)
final class RadarTrackVerifiedRequestPreparer: NSObject, Sendable {
    private let fraudSDK: RadarSDKFraud?
    private let options: [String: Sendable]

    init(fraudSDK: RadarSDKFraud?, options: [String: Sendable]) {
        self.fraudSDK = fraudSDK
        self.options = options
        super.init()
    }

    @objc(initWithOptions:)
    convenience init(options: [String: Sendable]) {
        self.init(
            fraudSDK: RadarSDKFraud.shared,
            options: options
        )
    }

    @objc(preparePayloadWithCompletionHandler:)
    // swiftlint:disable:next large_tuple
    func preparePayload() async -> (RadarStatus, RadarPreparedFraudPayload?, NSError?) {
        guard let fraudSDK else {
            RadarLogger.shared.error(
                "A compatible Radar Fraud SDK is required for verified requests."
            )
            return (.errorPlugin, nil, nil)
        }
        do {
            return (.success, try await fraudSDK.prepareFraudPayload(options: options), nil)
        } catch {
            return ((error as? RadarError)?.status ?? .errorBadRequest, nil, error as NSError)
        }
    }
}
