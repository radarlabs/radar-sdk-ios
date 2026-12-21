//
//  RadarAPIHelperMock.swift
//  RadarSDKTests
//
//  Copyright © 2019 Radar Labs, Inc. All rights reserved.
//

import Foundation

@testable import RadarSDK

/// Returns canned responses instead of making network requests, and records the last request.
///
/// Responses and statuses set for a URL take precedence over `mockResponse` and `mockStatus`.
class RadarAPIHelperMock: NSObject, APIRequesting {
    var mockStatus: RadarStatus = .success
    var mockResponse: [AnyHashable: Any] = [:]
    var mockError: Error?

    private(set) var lastMethod: String?
    private(set) var lastUrl: String?
    private(set) var lastHeaders: [AnyHashable: Any]?
    private(set) var lastParams: [AnyHashable: Any]?
    private(set) var lastTrace: RequestTrace?

    private var mockResponses: [String: [AnyHashable: Any]] = [:]
    private var mockStatuses: [String: RadarStatus] = [:]

    func request(  // swiftlint:disable:this function_parameter_count
        withMethod method: String,
        url: String,
        headers: [AnyHashable: Any]?,
        params: [AnyHashable: Any]?,
        logPayload: Bool,
        completionHandler: RadarAPIHelper.Completion?
    ) {
        lastMethod = method
        lastUrl = url
        lastHeaders = headers
        lastParams = params

        let response = mockResponses[url] ?? mockResponse
        let status = mockStatuses[url] ?? mockStatus
        completionHandler?(status, response, mockError as NSError?)
    }

    // Use the short overload so mocks that override it also see traced requests.
    func request(  // swiftlint:disable:this function_parameter_count
        withMethod method: String,
        url: String,
        headers: [AnyHashable: Any]?,
        params: [AnyHashable: Any]?,
        logPayload: Bool,
        prepareRequest: RadarAPIHelper.Preparation?,
        preparationFailureHandler: ((NSError) -> Void)?,
        trace: RequestTrace?,
        completionHandler: RadarAPIHelper.Completion?
    ) {
        // Requests that prepare their body (verified requests) were never mocked here; MainQueueAPIHelperMock mocks
        // them.
        guard prepareRequest == nil else {
            RadarAPIHelper().request(
                withMethod: method, url: url, headers: headers, params: params, logPayload: logPayload,
                prepareRequest: prepareRequest,
                preparationFailureHandler: preparationFailureHandler, trace: trace, completionHandler: completionHandler)
            return
        }
        lastTrace = trace
        request(
            withMethod: method, url: url, headers: Self.headers(headers, tracedBy: trace), params: params,
            logPayload: logPayload
        ) { status, response, error in
            trace?.end(status: status)
            completionHandler?(status, response, error)
        }
    }

    /// `headers` plus the trace's `traceparent`, as `RadarAPIHelper` sends them.
    static func headers(_ headers: [AnyHashable: Any]?, tracedBy trace: RequestTrace?) -> [AnyHashable: Any]? {
        guard let traceparent = trace?.traceparent else { return headers }
        var traced = headers ?? [:]
        traced["traceparent"] = traceparent
        return traced
    }

    func setMockResponse(_ response: [AnyHashable: Any], forMethod url: String) {
        mockResponses[url] = response
    }

    func setMockStatus(_ status: RadarStatus, forMethod url: String) {
        mockStatuses[url] = status
    }

    func setMockStatus(_ status: RadarStatus, response: [AnyHashable: Any], forMethod url: String) {
        mockStatuses[url] = status
        mockResponses[url] = response
    }
}
