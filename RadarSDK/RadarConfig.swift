//
//  RadarConfig.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation

@objc(RadarConfig) @objcMembers
class RadarConfig: NSObject {
    var meta: RadarMeta?
    var nonce: String?
    /// The App Attest key the server has registered for this install (`aak`)
    var appAttestKeyId: String?

    static func from(dictionary dict: [String: Any]?) -> RadarConfig? {
        let config = RadarConfig()

        if let dict {
            if let metaDict = dict["meta"] as? [String: Any] {
                config.meta = RadarMeta.from(dictionary: metaDict)
            }
            // The server sends the App Attest challenge as `aac` to SDKs with assertions. `nonce` is
            // only sent where older SDKs attest, and servers without `aac` send only `nonce`.
            if let challenge = (dict["aac"] as? String) ?? (dict["nonce"] as? String) {
                config.nonce = challenge
            }
            if let appAttestKeyId = dict["aak"] as? String {
                config.appAttestKeyId = appAttestKeyId
            }
        }

        return config
    }
}
