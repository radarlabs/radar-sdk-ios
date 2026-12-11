//
//  RadarMeta.swift
//  RadarSDK
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation

// unchecked Sendable is correct because we parse trackingOptions and it is not mutable
@objc(RadarMeta) @objcMembers
final class RadarMeta: NSObject, @unchecked Sendable {
    let trackingOptions: RadarTrackingOptions?
    let sdkConfiguration: RadarSdkConfiguration?
    
    init(trackingOptions: RadarTrackingOptions?, sdkConfiguration: RadarSdkConfiguration?) {
        self.trackingOptions = trackingOptions
        self.sdkConfiguration = sdkConfiguration
    }

    static func from(dictionary dict: [String: Any]?) -> RadarMeta? {
        var trackingOptions: RadarTrackingOptions? = nil
        var sdkConfiguration: RadarSdkConfiguration? = nil
        if let dict {
            if let trackingOptionsDict = dict["trackingOptions"] as? [String: Any] {
                trackingOptions = RadarTrackingOptions(from: trackingOptionsDict)
            }
            if let sdkConfigurationDict = dict["sdkConfiguration"] as? [String: Sendable] {
                sdkConfiguration = RadarSdkConfiguration(dict: sdkConfigurationDict)
            }
        }

        return RadarMeta(
            trackingOptions: trackingOptions,
            sdkConfiguration: sdkConfiguration,
        )
    }
}
