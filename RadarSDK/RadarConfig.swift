//
//  RadarConfig.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation

@objc(RadarConfig) @objcMembers
final class RadarConfig: NSObject, Sendable {
    let meta: RadarMeta?
    let nonce: String?
    
    init(meta: RadarMeta? = nil, nonce: String? = nil) {
        self.meta = meta
        self.nonce = nonce
    }

    static func from(dictionary dict: [String: Any]?) -> RadarConfig? {
        var meta: RadarMeta? = nil
        var nounceStr: String? = nil
        if let dict {
            if let metaDict = dict["meta"] as? [String: Any] {
                meta = RadarMeta.from(dictionary: metaDict)
            }
            if let nonce = dict["nonce"] as? String {
                nounceStr = nonce
            }
        }

        return RadarConfig(meta: meta, nonce: nounceStr)
    }
}
