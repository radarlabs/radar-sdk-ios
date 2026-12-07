//
//  RadarFraudBot.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation

/// Represents the result of bot detection for location verification. Only present when bot detection ran.
///
/// The values are strings so that values added by the server later are kept as-is.
///
/// - Warning: Note that these values should not be trusted unless you called `trackVerified()` instead of
///   `trackOnce()`.
///
/// - SeeAlso: https://radar.com/documentation/fraud
@objc(RadarFraudBot)
@objcMembers
public final class RadarFraudBot: NSObject {
    /// The result of bot detection. Current values are `good`, `bad`, `unknown`, and `not_detected`.
    public let result: String
    /// The type of bot detected, if any. Current values are `ai_agent`, `crawler`, `browser_automation`,
    /// `http_client`, `botnet`, and `unknown`.
    public let type: String?
    /// The confidence of bot detection, if any. Current values are `low`, `medium`, and `high`.
    public let confidence: String?
    /// The name of the bot detected, if any.
    public let name: String?

    // Returns `nil` unless `object` is a dictionary with a non-empty string `result`.
    init?(object: Any) {
        guard let dictionary = object as? NSDictionary,
            let result = dictionary["result"] as? String,
            !result.isEmpty
        else {
            return nil
        }

        self.result = result
        self.type = dictionary["type"] as? String
        self.confidence = dictionary["confidence"] as? String
        self.name = dictionary["name"] as? String
        super.init()
    }

    public func dictionaryValue() -> [AnyHashable: Any] {
        var dictionary: [AnyHashable: Any] = ["result": result]
        if let type {
            dictionary["type"] = type
        }
        if let confidence {
            dictionary["confidence"] = confidence
        }
        if let name {
            dictionary["name"] = name
        }
        return dictionary
    }
}
