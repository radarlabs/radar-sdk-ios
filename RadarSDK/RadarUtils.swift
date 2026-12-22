//
//  RadarUtils.swift
//  RadarSDK
//
//  Created by ShiCheng Lu on 12/19/25.
//  Copyright © 2025 Radar Labs, Inc. All rights reserved.
//

// swiftlint:disable file_length

import CoreTelephony
import Foundation
import OSLog
import SystemConfiguration
import UIKit

enum RadarConnectionType: String {
    case unknown = "unknown"
    case wifi = "wifi"
    case cellular5g = "cellular-5g"
    case cellularLte = "cellular-lte"
    case cellular3g = "cellular-3g"
    case cellular2g = "cellular-2g"
    case cellular = "cellular"
}

@objc(RadarUtils) @objcMembers
class RadarUtils: NSObject {  // swiftlint:disable:this type_body_length

    static let deviceModel = {
        var systemInfo = utsname()
        uname(&systemInfo)
        let machineMirror = Mirror(reflecting: systemInfo.machine)
        let identifier = machineMirror.children.reduce("") { identifier, element in
            guard let value = element.value as? Int8, value != 0 else { return identifier }
            return identifier + String(UnicodeScalar(UInt8(value)))
        }
        return identifier
    }()

    static var deviceOSName: String {
        get async {
            return await MainActor.run(resultType: String.self) {
                UIDevice.current.systemName
            }
        }
    }

    /// The OS version, formatted like `UIDevice.systemVersion` ("17.4", "17.4.1"). Read from `ProcessInfo`, so
    /// callers don't wait for the main actor (`UIDevice` is main-actor isolated).
    static let deviceOSVersion: String = {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        if version.patchVersion == 0 {
            return "\(version.majorVersion).\(version.minorVersion)"
        }
        return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    }()

    static let country = Locale.current.regionCode
    static let timeZoneOffset = NSNumber(value: TimeZone.current.secondsFromGMT())
    static let sdkVersion = "4.2.0"

    // Keeps the device ID lookup for the session once it succeeds. A nil result (e.g. before
    // first unlock after a reboot) is dropped, so the next request retries.
    private actor DeviceIdCache {
        private var lookup: Task<String?, Never>?

        func get() async -> String? {
            let lookup = self.lookup ?? Task { await RadarUtils.fetchDeviceId() }
            self.lookup = lookup
            let deviceId = await lookup.value
            if deviceId == nil, self.lookup == lookup {
                self.lookup = nil
            }
            return deviceId
        }
    }

    private static let deviceIdCache = DeviceIdCache()

    static var deviceId: String? {
        get async {
            await deviceIdCache.get()
        }
    }

    private static func fetchDeviceId() async -> String? {  // swiftlint:disable:this function_body_length
        let service = "com.radar"
        let account = "com.radar.kDeviceId"

        let query =
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: service,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecAttrSynchronizable as String: false,
            ] as CFDictionary

        var dataTypeREF: CFTypeRef?

        let status = SecItemCopyMatching(query, &dataTypeREF)

        if status == errSecSuccess, let data = dataTypeREF as? Data {
            if let deviceId = String(data: data, encoding: .utf8), !deviceId.isEmpty {
                return deviceId
            }
        } else {
            Logger().log("Error reading from keychain | status = \(status)")
        }

        let deviceId = await MainActor.run(resultType: String?.self) {
            UIDevice.current.identifierForVendor?.uuidString
        }
        guard let deviceId,
            let data = deviceId.data(using: .utf8)
        else {
            Logger().log("Error getting deviceId")
            return nil
        }

        let attributes =
            [
                kSecClass: kSecClassGenericPassword,
                kSecAttrService: service,
                kSecAttrAccount: account,
                kSecValueData: data,
                kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
                kSecAttrSynchronizable: false,
            ] as CFDictionary
        let addStatus = SecItemAdd(attributes, nil)
        if addStatus == errSecDuplicateItem {
            var existingData: CFTypeRef?
            if SecItemCopyMatching(query, &existingData) == errSecSuccess,
                let data = existingData as? Data,
                let storedDeviceId = String(data: data, encoding: .utf8),
                !storedDeviceId.isEmpty
            {
                return storedDeviceId
            }
        }
        if addStatus != errSecSuccess {
            Logger().log("Error saving to keychain | addStatus = \(addStatus)")
            return nil
        }
        return deviceId
    }

    static let deviceType: String = "iOS"
    static let deviceMake: String = "Apple"
    /// The cross-platform SDK type reported for apps that call the SDK directly instead of through a wrapper.
    static let nativeXPlatformSDKType: String = "Native"
    static var networkType: RadarConnectionType {
        guard let reachability = SCNetworkReachabilityCreateWithName(nil, "google.com") else {
            return .unknown
        }
        var flags: SCNetworkReachabilityFlags = []
        SCNetworkReachabilityGetFlags(reachability, &flags)

        // 3. Determine connectivity from the flags
        let isReachable = flags.contains(.reachable)
        if !isReachable {
            return .unknown
        }

        let isWWAN = flags.contains(.isWWAN)
        if !isWWAN {
            return .wifi
        }

        guard let carrierTypes = CTTelephonyNetworkInfo().serviceCurrentRadioAccessTechnology,
            !carrierTypes.isEmpty
        else {
            return .unknown
        }

        let networkInfo = CTTelephonyNetworkInfo()
        if let technology = networkInfo.serviceCurrentRadioAccessTechnology?.values.first {
            if technology == "CTRadioAccessTechnologyNR" {
                return .cellular5g
            } else if technology == "CTRadioAccessTechnologyLTE" {
                return .cellularLte
            } else if technology.contains("UMTS") || technology.contains("WCDMA") {
                return .cellular3g
            } else if technology.contains("GSM") || technology.contains("EDGE") {
                return .cellular2g
            }
        }
        return .cellular
    }
    @available(*, deprecated, renamed: "networkType.rawValue")
    static var networkTypeString: String {
        return networkType.rawValue
    }

    static var appInfo: [String: String] {
        var info = Bundle.main.infoDictionary ?? [:]
        info.merge(Bundle.main.localizedInfoDictionary ?? [:]) { (_, new) in new }

        return info.isEmpty
            ? [:]
            : [
                "name": info["CFBundleDisplayName"] as? String ?? "",
                "version": info["CFBundleShortVersionString"] as? String ?? "",
                "build": info["CFBundleVersion"] as? String ?? "",
                "namespace": Bundle.main.bundleIdentifier ?? "",
            ]
    }

    #if targetEnvironment(simulator)
        static let isSimulator: Bool = true
    #else
        static let isSimulator: Bool = false
    #endif

    static let locationBackgroundMode: Bool = {
        guard let info = Bundle.main.infoDictionary,
            let backgroundModes = info["UIBackgroundModes"] as? [String]
        else {
            return false
        }
        return backgroundModes.contains("location")
    }()

    nonisolated(unsafe) private static let authLocationManager = CLLocationManager()

    static var locationAuthorization: String {
        locationAuthorization(for: authorizationStatus)
    }

    /// The device's authorization status, from a synchronous call to Core Location.
    static var authorizationStatus: CLAuthorizationStatus {
        authLocationManager.authorizationStatus
    }

    /// The `locationAuthorization` request value for `status`.
    @objc(locationAuthorizationForStatus:)
    static func locationAuthorization(for status: CLAuthorizationStatus) -> String {
        switch status {
        case .authorizedWhenInUse:
            return "GRANTED_FOREGROUND"
        case .authorizedAlways:
            return "GRANTED_BACKGROUND"
        case .denied:
            return "DENIED"
        case .restricted:
            return "DENIED"
        case .notDetermined:
            return "NOT_DETERMINED"
        @unknown default:
            return "NOT_DETERMINED"
        }
    }

    static var locationAccuracyAuthorization: String {
        locationAccuracyAuthorization(for: accuracyAuthorization)
    }

    /// The device's accuracy authorization, from a synchronous call to Core Location.
    static var accuracyAuthorization: CLAccuracyAuthorization {
        authLocationManager.accuracyAuthorization
    }

    /// The `locationAccuracyAuthorization` request value for `accuracy`.
    @objc(locationAccuracyAuthorizationForAccuracy:)
    static func locationAccuracyAuthorization(for accuracy: CLAccuracyAuthorization) -> String {
        switch accuracy {
        case .reducedAccuracy:
            return "REDUCED"
        case .fullAccuracy:
            return "FULL"
        @unknown default:
            return "FULL"
        }
    }

    static var foreground: Bool {
        get async {
            return await MainActor.run(resultType: Bool.self) {
                UIApplication.shared.applicationState != .background
            }
        }
    }

    /// Whether the app is in the foreground, or nil when called off the main thread, where `applicationState` can't be
    /// read. Never waits for the main thread.
    ///
    /// Use this only when capturing the foreground state isn't a hard requirement, as in tracing, since callers off the
    /// main thread get nil. Code that needs the state should read `foreground` instead.
    static var foregroundIfOnMainThread: Bool? {
        guard Thread.isMainThread else { return nil }
        return MainActor.assumeIsolated { UIApplication.shared.applicationState != .background }
    }

    static var backgroundTimeRemaining: TimeInterval {
        get async {
            return await MainActor.run(resultType: TimeInterval.self) {
                let remaining = UIApplication.shared.backgroundTimeRemaining
                return remaining == TimeInterval.greatestFiniteMagnitude ? 180 : remaining
            }
        }
    }

    static func dictionary<T: Encodable>(from value: T) -> [String: Any]? {
        guard let data = try? JSONEncoder().encode(value),
            let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return dict
    }

    static func dictionaryToJson(_ dict: [String: Any]?) -> String {
        guard let dict = dict else { return "{}" }

        let jsonObject: Any
        if JSONSerialization.isValidJSONObject(dict) {
            jsonObject = dict
        } else {
            // Drop only the offending values rather than discarding the whole payload.
            // JSONSerialization throws an NSException (not a Swift error) for these, which
            // Swift do/catch can't catch — so we must sanitize *before* serializing.
            RadarLogger.shared.warning("RadarUtils.dictionaryToJson: input contained non-JSON values; sanitizing")
            jsonObject = jsonSanitized(dict) ?? [:]
        }

        do {
            let data = try JSONSerialization.data(withJSONObject: jsonObject)
            return String(data: data, encoding: .utf8) ?? "{}"
        } catch {
            RadarLogger.shared.warning("RadarUtils.dictionaryToJson failed: \(error.localizedDescription)")
            return "{}"
        }
    }

    static func dictionaryForLocation(_ location: CLLocation) -> [String: Any] {
        return location.toDict()
    }

    static func locationForDictionary(_ dict: [String: Any]?) -> CLLocation {
        if let dict {
            return CLLocation.from(dict: dict) ?? CLLocation(latitude: 0, longitude: 0)
        } else {
            return CLLocation(latitude: 0, longitude: 0)
        }
    }

    static let isoDateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSZ"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter
    }()

    static func escapeNonAsciiCharacters(_ string: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(string.utf16.count)
        for codeUnit in string.utf16 {
            if codeUnit < 0x80, let scalar = Unicode.Scalar(codeUnit) {
                escaped.unicodeScalars.append(scalar)
            } else {
                escaped += String(format: "\\u%04x", codeUnit)
            }
        }
        return escaped
    }

    static func jsonSanitized(_ value: Any) -> Any? {
        switch value {
        case let dict as [AnyHashable: Any]:
            return dict.reduce(into: [String: Any]()) { result, pair in
                guard let key = pair.key as? String else { return }  // drop non-string keys
                if let sanitized = jsonSanitized(pair.value) {
                    result[key] = sanitized
                }
            }
        case let array as [Any]:
            return array.compactMap { jsonSanitized($0) }
        case is String, is NSNull:
            return value
        case let number as NSNumber:
            return number.doubleValue.isFinite ? number : nil  // reject NaN/±Inf
        default:
            return nil  // Data, Date, URL, custom objects
        }
    }

    /// Returns a copy of `dict` that keeps only JSON values: strings, finite numbers, bools,
    /// nested JSON objects, and arrays of those. Anything else (null, Date, Data, custom
    /// objects, non-string keys) is dropped. Numbers and bools stay `NSNumber`, so readers can
    /// keep casting with `as? Double` / `as? Int` / `as? Bool` as they would on the original.
    static func jsonSendable(_ dict: [String: Any]?) -> [String: Sendable]? {
        guard let dict else {
            return nil
        }
        return dict.compactMapValues { jsonSendableValue($0) }
    }

    private static func jsonSendableValue(_ value: Any) -> Sendable? {
        switch value {
        case let string as String:
            return string
        case let number as NSNumber:
            // Keep NSNumber (it's Sendable) rather than converting to Int/Double/Bool: a native
            // Swift Int in an existential fails `as? Double`, while NSNumber bridges to any of them.
            return number.doubleValue.isFinite ? number : nil  // reject NaN/±Inf
        case let dict as [AnyHashable: Any]:
            return dict.reduce(into: [String: Sendable]()) { result, pair in
                guard let key = pair.key as? String, let sanitized = jsonSendableValue(pair.value) else { return }
                result[key] = sanitized
            }
        case let array as [Any]:
            return array.compactMap { jsonSendableValue($0) }
        default:
            return nil
        }
    }

    static func jsonData(_ dict: NSDictionary?) -> Data? {
        guard let dict = dict else { return nil }
        let jsonObject: Any = JSONSerialization.isValidJSONObject(dict) ? dict : (jsonSanitized(dict) ?? [:])
        return try? JSONSerialization.data(withJSONObject: jsonObject)
    }

}

internal extension CLLocation {
    func toDict() -> [String: Any] {
        var dict: [String: Any] = [
            "latitude": coordinate.latitude,
            "longitude": coordinate.longitude,
            "horizontalAccuracy": horizontalAccuracy,
            "verticalAccuracy": verticalAccuracy,
            "timestamp": timestamp,
        ]
        if #available(iOS 15.0, *) {
            if let sourceInformation = sourceInformation {
                dict["mocked"] = (sourceInformation.isSimulatedBySoftware || sourceInformation.isProducedByAccessory)
            }
        }
        return dict
    }

    static func from(dict: [String: Any]) -> CLLocation? {
        guard let latitude = dict["latitude"] as? CLLocationDegrees,
            let longitude = dict["longitude"] as? CLLocationDegrees
        else {
            return nil
        }
        let horizontalAccuracy = dict["horizontalAccuracy"] as? CLLocationAccuracy ?? 0
        let verticalAccuracy = dict["verticalAccuracy"] as? CLLocationAccuracy ?? 0
        let timestamp = dict["timestamp"] as? Date ?? Date()

        let coordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        let location = CLLocation(coordinate: coordinate, altitude: 0, horizontalAccuracy: horizontalAccuracy, verticalAccuracy: verticalAccuracy, timestamp: timestamp)

        return location
    }
}

struct RadarError: Error {
    let status: RadarStatus
    let message: String?

    init(status: RadarStatus) {
        self.status = status
        self.message = nil
    }
    init(status: RadarStatus, message: String) {
        self.status = status
        self.message = message
    }
}

extension Sequence {
    /// Returns nil if `transform` returns nil for any element. Model arrays use this instead of
    /// `compactMap` because one malformed element must reject the whole array.
    func mapAll<T>(_ transform: (Element) -> T?) -> [T]? {
        var result: [T] = []
        for element in self {
            guard let value = transform(element) else { return nil }
            result.append(value)
        }
        return result
    }
}
