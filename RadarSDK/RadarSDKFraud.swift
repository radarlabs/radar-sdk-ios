//
//  RadarSDKFraud.swift
//  RadarSDK
//
//  Created by ShiCheng Lu on 7/13/26.
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation
import Security

final class RadarSDKFraud: @unchecked Sendable {

    let instance: NSObject

    private static let requiredCoreCompatibilityVersion = 1
    private static let coreCompatibilityVersionSelector =
        NSSelectorFromString("coreCompatibilityVersion")

    init?(instance: NSObject) {
        guard instance.responds(to: Self.initializeSelector),
            instance.responds(to: Self.prepareFraudPayloadSelector),
            instance.responds(to: Self.isSharingSelector),
            instance.responds(to: Self.clearSharingSelector)
        else {
            RadarLogger.shared.warning(
                "RadarSDKFraud is incompatible with this Core SDK; update the fraud SDK to a compatible version."
            )
            return nil
        }

        if instance.responds(to: Self.coreCompatibilityVersionSelector) {
            guard
                let version = instance.perform(
                    Self.coreCompatibilityVersionSelector
                )?.takeUnretainedValue() as? NSNumber,
                version == NSNumber(value: Self.requiredCoreCompatibilityVersion)
            else {
                RadarLogger.shared.warning(
                    "Installed Radar Fraud SDK is incompatible with this Radar SDK. "
                        + "Update to compatible Radar SDK and Radar Fraud SDK versions."
                )
                return nil
            }
        } else {
            // Older encryption-capable Fraud SDKs predate the compatibility marker.
            RadarLogger.shared.warning(
                "Installed Radar Fraud SDK does not report compatibility with this Radar SDK. "
                    + "Continuing with the available Fraud SDK methods."
            )
        }

        self.instance = instance
    }

    static let shared: RadarSDKFraud? = {
        guard let radarSDKFraudClass = NSClassFromString("RadarSDKFraud") as? NSObject.Type else {
            return nil
        }
        return fromSharedInstance(of: radarSDKFraudClass)
    }()

    static func fromSharedInstance(of radarSDKFraudClass: NSObject.Type) -> RadarSDKFraud? {
        let sharedInstanceSelector = NSSelectorFromString("sharedInstance")
        // `sharedInstance` returns an unowned (+0) reference. Taking it as retained over-releases the
        // fraud SDK's singleton, which frees it when this wrapper rejects an incompatible SDK.
        guard radarSDKFraudClass.responds(to: sharedInstanceSelector),
            let result = radarSDKFraudClass.perform(sharedInstanceSelector),
            let instance = result.takeUnretainedValue() as? NSObject
        else {
            return nil
        }
        return RadarSDKFraud(instance: instance)
    }

    static let initializeSelector = NSSelectorFromString("initializeWithOptions:")
    public func initialize(options: [String: Any]) {
        instance.perform(RadarSDKFraud.initializeSelector, with: options)
    }

    static let isSharingSelector = NSSelectorFromString("isSharing")
    public func isSharing() -> Bool {
        let imp = instance.method(for: RadarSDKFraud.isSharingSelector)

        typealias Function = @convention(c) (AnyObject, Selector) -> Bool
        let function = unsafeBitCast(imp, to: Function.self)

        let result = function(instance, RadarSDKFraud.isSharingSelector)
        return result
    }

    static let clearSharingSelector = NSSelectorFromString("clearSharing")
    public func clearSharing() {
        instance.perform(RadarSDKFraud.clearSharingSelector)
    }

    static let appAttestKeyIdSelector = NSSelectorFromString("appAttestKeyId")
    /// The App Attest key the fraud SDK has stored, sent on verified /config so the server can confirm it as `aak`.
    /// Nil when there's no key, or the fraud SDK predates App Attest assertions.
    func appAttestKeyId() -> String? {
        guard instance.responds(to: Self.appAttestKeyIdSelector) else {
            return nil
        }
        return instance.perform(Self.appAttestKeyIdSelector)?.takeUnretainedValue() as? String
    }

    static let prepareFraudPayloadSelector = NSSelectorFromString(
        "prepareFraudPayloadWithOptions:completionHandler:"
    )

    func prepareFraudPayload(
        options: [String: Any]
    ) async throws -> RadarPreparedFraudPayload {
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<RadarPreparedFraudPayload, Error>) in

            let completionHandler: @convention(block) ([String: Any]?) -> Void = { result in
                guard
                    result?["error"] == nil,
                    let instance = result?["preparedPayload"] as? NSObject,
                    let prepared = RadarPreparedFraudPayload(instance: instance)
                else {
                    continuation.resume(
                        throwing: RadarError(
                            status: .errorBadRequest,
                            message: "Failed to prepare fraud payload"
                        )
                    )
                    return
                }

                continuation.resume(returning: prepared)
            }

            instance.perform(
                Self.prepareFraudPayloadSelector,
                with: options,
                with: completionHandler
            )
        }
    }
}

// The fraud SDK object holds immutable collected signals.
// Each seal creates its own encryption state.
@objc(RadarPreparedFraudPayloadWrapper)
final class RadarPreparedFraudPayload: NSObject, @unchecked Sendable {
    private let instance: NSObject

    private static let sealSelector = NSSelectorFromString(
        "sealWithOptions:"
    )
    private static let assertSelector = NSSelectorFromString(
        "assertWithOptions:completionHandler:"
    )

    static let appAttestKeyIdHeader = "X-Radar-App-Attest-Key-Id"
    static let appAttestAssertionHeader = "X-Radar-App-Attest-Assertion"

    struct AppAttestAssertion: Equatable {
        let keyId: String
        let assertion: String
    }

    /// How long to wait for the fraud SDK's assertion before sending the request without one.
    var assertionTimeout: TimeInterval = 1

    init?(instance: NSObject) {
        guard instance.responds(to: Self.sealSelector) else {
            return nil
        }
        self.instance = instance
        super.init()
    }

    func seal(options: [String: Any]) throws -> String {
        let result =
            instance.perform(
                Self.sealSelector,
                with: options
            )?.takeUnretainedValue() as? [String: Any]

        guard
            result?["error"] == nil,
            let payload = result?["payload"] as? String,
            !payload.isEmpty
        else {
            throw RadarError(
                status: .errorBadRequest,
                message: "Failed to encrypt request body"
            )
        }

        return payload
    }

    func getEncryptedPayload(
        coreBody: Data,
        canonicalRoute: String,
        origin: String? = nil,
        product: String? = nil,
        sdkVersion: String?,
        authorization: String?
    ) throws -> String {
        var options: [String: Any] = [
            "body": coreBody,
            "method": "POST",
            "canonicalRoute": canonicalRoute,
            "encryptionAttemptId":
                try Self.makeFraudEncryptionAttemptId(),
            "issuedAt": Int(Date().timeIntervalSince1970),
        ]
        options["origin"] = origin
        options["product"] = product
        options["sdkVersion"] = sdkVersion
        options["authorization"] = authorization

        return try seal(options: options)
    }

    @objc(prepareRequest:error:)
    func prepareRequest(_ request: URLRequest) throws -> URLRequest {
        guard
            request.httpMethod == "POST",
            let route = request.url?.path,
            let coreBody = request.httpBody
        else {
            throw RadarError(
                status: .errorBadRequest,
                message: "Request encryption requires a POST request with a URL and body"
            )
        }

        let encryptedPayload = try getEncryptedPayload(
            coreBody: coreBody,
            canonicalRoute: route,
            origin: request.value(
                forHTTPHeaderField: "X-Radar-Mobile-Origin"
            ),
            product: request.value(
                forHTTPHeaderField: "X-Radar-Product"
            ),
            sdkVersion: request.value(
                forHTTPHeaderField: "X-Radar-SDK-Version"
            ),
            authorization: request.value(
                forHTTPHeaderField: "Authorization"
            )
        )

        var preparedRequest = request
        preparedRequest.httpBody = Data(encryptedPayload.utf8)
        return preparedRequest
    }

    /// Asserts over a sealed body when the fraud SDK supports it. Returns nil when it doesn't, has no
    /// key to assert with, fails, or doesn't answer within `assertionTimeout`; the request then goes out
    /// without App Attest headers.
    func assert(payload: String, method: String, canonicalRoute: String) async -> AppAttestAssertion? {
        guard instance.responds(to: Self.assertSelector) else {
            return nil
        }

        let options: [String: Any] = ["payload": payload, "method": method, "canonicalRoute": canonicalRoute]
        return await withCheckedContinuation { (continuation: CheckedContinuation<AppAttestAssertion?, Never>) in
            let once = ResumeOnce(continuation)
            DispatchQueue.global().asyncAfter(deadline: .now() + assertionTimeout) {
                if once.resume(returning: nil) {
                    RadarLogger.shared.warning("App Attest assertion timed out; sending the request without one.")
                }
            }
            let completionHandler: @convention(block) ([String: Any]?) -> Void = { result in
                guard
                    let keyId = result?["appAttestKeyId"] as? String,
                    let assertion = result?["appAttestAssertion"] as? String
                else {
                    once.resume(returning: nil)
                    return
                }
                once.resume(returning: AppAttestAssertion(keyId: keyId, assertion: assertion))
            }

            instance.perform(
                Self.assertSelector,
                with: options,
                with: completionHandler
            )
        }
    }

    /// Adds App Attest headers to a request already sealed by `prepareRequest(_:)`, asserting over its
    /// exact body. Returns the request unchanged when there's no assertion. Call once per attempt,
    /// after `prepareRequest(_:)`, so every retry gets a new assertion.
    func assertRequest(_ request: URLRequest) async -> URLRequest {
        guard
            let method = request.httpMethod,
            let route = request.url?.path,
            let body = request.httpBody,
            let payload = String(data: body, encoding: .utf8),
            let assertion = await assert(payload: payload, method: method, canonicalRoute: route)
        else {
            return request
        }

        var assertedRequest = request
        assertedRequest.setValue(assertion.keyId, forHTTPHeaderField: Self.appAttestKeyIdHeader)
        assertedRequest.setValue(assertion.assertion, forHTTPHeaderField: Self.appAttestAssertionHeader)
        return assertedRequest
    }

    @objc(assertRequest:completionHandler:)
    func assertRequest(_ request: URLRequest, completionHandler: @escaping @Sendable (URLRequest) -> Void) {
        Task {
            completionHandler(await self.assertRequest(request))
        }
    }

    static func makeFraudEncryptionAttemptId() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 16)

        let status = SecRandomCopyBytes(
            kSecRandomDefault,
            bytes.count,
            &bytes
        )

        guard status == errSecSuccess else {
            throw RadarError(
                status: .errorBadRequest,
                message: "Failed to generate encryption attempt ID"
            )
        }

        return Data(bytes)
            .base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Resumes a continuation at most once, so a late or repeated callback is ignored instead of trapping.
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Never>?

    init(_ continuation: CheckedContinuation<T, Never>) {
        self.continuation = continuation
    }

    /// Returns whether this call resumed the continuation.
    @discardableResult
    func resume(returning value: T) -> Bool {
        lock.lock()
        let continuation = continuation
        self.continuation = nil
        lock.unlock()
        continuation?.resume(returning: value)
        return continuation != nil
    }
}
