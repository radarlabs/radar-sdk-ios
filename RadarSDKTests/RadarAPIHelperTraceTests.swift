//
//  RadarAPIHelperTraceTests.swift
//  RadarSDKTests
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation
import XCTest

@testable import RadarSDK

/// Records what `RadarAPIHelper` does with a request's trace.
private final class FakeRequestTrace: NSObject, RequestTrace, @unchecked Sendable {
    let traceparent: String?
    private let lock = NSLock()
    private var recorded: [String] = []
    private(set) var startedURL: String?
    private(set) var startedHeaders: [AnyHashable: Any]?
    private(set) var networkError: NSError?

    init(traceparent: String?) {
        self.traceparent = traceparent
    }

    var events: [String] {
        lock.withLock { recorded }
    }

    func record(_ event: String) {
        lock.withLock { recorded.append(event) }
    }

    func requestStarted(url: String, headers: [AnyHashable: Any]?, queueNanos: UInt64) {
        startedURL = url
        startedHeaders = headers
        record("started")
    }

    func setResendCount(_ count: Int) {
        record("resend \(count)")
    }

    func end(networkError error: NSError) {
        networkError = error
        record("network error")
    }

    func end(status: RadarStatus) {
        record("end \(Radar.stringForStatus(status))")
    }
}

/// Answers requests with replies queued per URL path, so concurrent tests don't share replies.
private final class TraceStubURLProtocol: URLProtocol {
    enum Reply {
        case response(statusCode: Int, body: Data)
        case failure(URLError.Code)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var replies: [String: [Reply]] = [:]
    nonisolated(unsafe) private static var requests: [String: [URLRequest]] = [:]

    static func enqueue(_ reply: Reply, path: String) {
        lock.withLock { replies[path, default: []].append(reply) }
    }

    static func requests(path: String) -> [URLRequest] {
        lock.withLock { requests[path] ?? [] }
    }

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let path = request.url?.path ?? ""
        let reply: Reply? = Self.lock.withLock {
            Self.requests[path, default: []].append(request)
            return Self.replies[path]?.isEmpty == false ? Self.replies[path]?.removeFirst() : nil
        }
        switch reply ?? .failure(.cannotFindHost) {
        case .response(let statusCode, let body):
            let response = HTTPURLResponse(url: request.url!, statusCode: statusCode, httpVersion: "1.1", headerFields: nil)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: body)
            client?.urlProtocolDidFinishLoading(self)
        case .failure(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }

    override func stopLoading() {}
}

final class RadarAPIHelperTraceTests: XCTestCase {
    private var helper: RadarAPIHelper!
    private var path = ""
    private var url: String { "https://api.radar.io\(path)" }

    override func setUp() {
        super.setUp()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TraceStubURLProtocol.self]
        helper = RadarAPIHelper(standardSession: URLSession(configuration: configuration))
        path = "/v1/trace-test/\(UUID().uuidString)"
    }

    func test_callbackSessionsUseOptionsSetAfterClientCreation() throws {
        let saved = RadarUserDefaults.object(forKey: .initializeOptions)
        defer { RadarUserDefaults.set(saved, forKey: .initializeOptions) }
        RadarSettings.initializeOptions = nil

        // A log can create the client before the app sets its timeout.
        let client = RadarAPIClient()
        let standard = try XCTUnwrap(client.apiHelper as? RadarAPIHelper)
        let replay = try XCTUnwrap(client.replayApiHelper as? RadarAPIHelper)
        for (helper, timeout) in [(standard, 10.0), (replay, 25.0)] {
            let session = try XCTUnwrap(helper.session as? URLSession)
            XCTAssertEqual(session.configuration.timeoutIntervalForResource, timeout)
        }

        let options = RadarInitializeOptions()
        options.networkTimeoutInterval = 45
        RadarSettings.initializeOptions = options
        for (helper, timeout) in [(standard, 45.0), (replay, 112.5)] {
            let session = try XCTUnwrap(helper.session as? URLSession)
            XCTAssertEqual(session.configuration.timeoutIntervalForRequest, timeout)
            XCTAssertEqual(session.configuration.timeoutIntervalForResource, timeout)
            XCTAssertTrue(session === (helper.session as? URLSession))
        }
    }

    func test_updatesLocationAndReplayAgesWhenTheRequestIsSent() throws {
        TraceStubURLProtocol.enqueue(.response(statusCode: 200, body: Data("{}".utf8)), path: path)
        let finished = expectation(description: "Track completes")
        // The location is a second old when the client hands the request to the helper.
        let location = Int(Date().timeIntervalSince1970 * 1000) - 1000
        var sentBody: Data?
        helper.request(
            withMethod: "POST", url: url, headers: nil,
            params: ["locationMs": location, "updatedAtMsDiff": 0, "replays": [["locationMs": location - 100]]],
            logPayload: false,
            prepareRequest: { request, _ in
                sentBody = request.httpBody
                return request
            }, preparationFailureHandler: nil,
            completionHandler: { status, _, _ in
                XCTAssertTrue(Thread.isMainThread)
                XCTAssertEqual(status, .success)
                finished.fulfill()
            })
        wait(for: [finished], timeout: 5)
        let body = try XCTUnwrap(sentBody)
        let params = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        let age = try XCTUnwrap(params["updatedAtMsDiff"] as? Int)
        XCTAssertGreaterThanOrEqual(age, 1000)
        XCTAssertEqual((params["replays"] as? [[String: Int]])?.first?["updatedAtMsDiff"], age + 100)
    }

    func test_httpStatusMappingPreservesResponseBody() {
        let cases: [(Int, RadarStatus)] = [
            (302, .success), (400, .errorBadRequest), (401, .errorUnauthorized), (402, .errorPaymentRequired),
            (403, .errorForbidden), (404, .errorNotFound), (409, .errorUnknown), (429, .errorRateLimit), (503, .errorServer),
        ]
        for (code, expected) in cases {
            TraceStubURLProtocol.enqueue(.response(statusCode: code, body: Data(#"{"key":1}"#.utf8)), path: path)
            let finished = expectation(description: "HTTP \(code)")
            helper.request(
                withMethod: "GET", url: url, headers: nil, params: nil, logPayload: false
            ) { status, body, error in
                XCTAssertEqual(status, expected)
                XCTAssertEqual(body?["key"] as? Int, 1)
                XCTAssertNil(error)
                finished.fulfill()
            }
            wait(for: [finished], timeout: 5)
        }
    }

    func test_sendsTraceparent_andEndsTraceBeforeCompletion() throws {
        TraceStubURLProtocol.enqueue(.response(statusCode: 200, body: Data(#"{"meta":{"code":200}}"#.utf8)), path: path)
        let trace = FakeRequestTrace(traceparent: "00-0123456789abcdef0123456789abcdef-0123456789abcdef-01")

        let status = request(trace: trace, headers: ["X-Radar-Network-Type": "wifi"])

        XCTAssertEqual(status, .success)
        XCTAssertEqual(trace.events, ["started", "end SUCCESS", "completion"])
        XCTAssertEqual(trace.startedURL, url)
        XCTAssertEqual(trace.startedHeaders?["X-Radar-Network-Type"] as? String, "wifi")
        let sent = try XCTUnwrap(TraceStubURLProtocol.requests(path: path).first)
        XCTAssertEqual(sent.value(forHTTPHeaderField: "traceparent"), trace.traceparent)
    }

    func test_sendsNoTraceparent_whenTheTraceHasNone() throws {
        TraceStubURLProtocol.enqueue(.response(statusCode: 200, body: Data("{}".utf8)), path: path)
        let trace = FakeRequestTrace(traceparent: nil)

        _ = request(trace: trace)

        let sent = try XCTUnwrap(TraceStubURLProtocol.requests(path: path).first)
        XCTAssertNil(sent.value(forHTTPHeaderField: "traceparent"))
        XCTAssertEqual(trace.events, ["started", "end SUCCESS", "completion"])
    }

    func test_endsTraceWithTheResponseStatus() {
        TraceStubURLProtocol.enqueue(.response(statusCode: 404, body: Data("{}".utf8)), path: path)
        let trace = FakeRequestTrace(traceparent: nil)

        XCTAssertEqual(request(trace: trace), .errorNotFound)
        XCTAssertEqual(trace.events, ["started", "end ERROR_NOT_FOUND", "completion"])
    }

    func test_mapsUnsupportedSDKVersionOnlyForMatching400Responses() throws {
        let cases: [(meta: Any, expected400: RadarStatus)] = [
            (
                ["errorType": "unsupported_sdk_version"],
                .errorUnsupportedSDKVersion
            ),
            (["errorType": "another_error"], .errorBadRequest),
            (["errorType": 123], .errorBadRequest),
            (["errorType": NSNull()], .errorBadRequest),
            (["errorCode": "unsupported_sdk_version"], .errorBadRequest),
            (["message": "Unsupported SDK version"], .errorBadRequest),
            (NSNull(), .errorBadRequest),
        ]
        for statusCode in [400, 401, 500] {
            for scenario in cases {
                let body = try JSONSerialization.data(
                    withJSONObject: ["meta": scenario.meta]
                )
                TraceStubURLProtocol.enqueue(
                    .response(statusCode: statusCode, body: body),
                    path: path
                )
                let trace = FakeRequestTrace(traceparent: nil)
                let expected: RadarStatus =
                    switch statusCode {
                    case 400: scenario.expected400
                    case 401: .errorUnauthorized
                    default: .errorServer
                    }

                XCTAssertEqual(request(trace: trace), expected)
                XCTAssertEqual(
                    trace.events,
                    [
                        "started",
                        "end \(Radar.stringForStatus(expected))",
                        "completion",
                    ]
                )
            }
        }
    }

    func test_endsTraceWithServerError_forABodyThatIsNotJSON() {
        TraceStubURLProtocol.enqueue(.response(statusCode: 502, body: Data("<html>".utf8)), path: path)
        let trace = FakeRequestTrace(traceparent: nil)

        XCTAssertEqual(request(trace: trace), .errorServer)
        XCTAssertEqual(trace.events, ["started", "end ERROR_SERVER", "completion"])
    }

    func test_endsTraceWithTheNetworkError() {
        TraceStubURLProtocol.enqueue(.failure(.timedOut), path: path)
        let trace = FakeRequestTrace(traceparent: nil)

        XCTAssertEqual(request(trace: trace), .errorNetwork)
        XCTAssertEqual(trace.events, ["started", "network error", "completion"])
        XCTAssertEqual(trace.networkError?.domain, NSURLErrorDomain)
        XCTAssertEqual(trace.networkError?.code, NSURLErrorTimedOut)
    }

    func test_recordsTheResend_afterALostConnection() {
        TraceStubURLProtocol.enqueue(.failure(.networkConnectionLost), path: path)
        TraceStubURLProtocol.enqueue(.response(statusCode: 200, body: Data("{}".utf8)), path: path)
        let trace = FakeRequestTrace(traceparent: "00-0123456789abcdef0123456789abcdef-0123456789abcdef-01")

        XCTAssertEqual(request(trace: trace), .success)
        XCTAssertEqual(trace.events, ["started", "resend 1", "end SUCCESS", "completion"])
        let sent = TraceStubURLProtocol.requests(path: path)
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent.last?.value(forHTTPHeaderField: "traceparent"), trace.traceparent)
    }

    func test_endsTraceWithBadRequest_whenPreparationFails() {
        let trace = FakeRequestTrace(traceparent: nil)
        let failed = expectation(description: "Preparation failure handler")

        helper.request(
            withMethod: "POST", url: url, headers: nil, params: ["key": "value"], logPayload: false,

            prepareRequest: { _, error in
                error?.pointee = NSError(domain: "test", code: 1)
                return nil
            },
            preparationFailureHandler: { _ in
                trace.record("preparation failure")
                failed.fulfill()
            },
            trace: trace,
            completionHandler: { _, _, _ in XCTFail("Preparation failures don't call the completion handler") }
        )
        wait(for: [failed], timeout: 5)

        XCTAssertEqual(trace.events, ["started", "end ERROR_BAD_REQUEST", "preparation failure"])
        XCTAssertTrue(TraceStubURLProtocol.requests(path: path).isEmpty)
    }

    func test_requestsWithoutATraceStillComplete() {
        TraceStubURLProtocol.enqueue(.response(statusCode: 200, body: Data("{}".utf8)), path: path)
        let finished = expectation(description: "Completion")

        let completion: RadarAPIHelper.Completion = { status, _, _ in
            XCTAssertEqual(status, .success)
            finished.fulfill()
        }
        helper.request(
            withMethod: "GET", url: url, headers: nil, params: nil, logPayload: false,
            completionHandler: completion)
        wait(for: [finished], timeout: 5)
    }

    /// Sends a GET through the traced overload and returns its status once the completion handler has run.
    private func request(trace: FakeRequestTrace, headers: [String: String]? = nil) -> RadarStatus {
        let finished = expectation(description: "Completion")
        var result: RadarStatus = .errorUnknown
        helper.request(
            withMethod: "GET", url: url, headers: headers, params: nil, logPayload: false,
            prepareRequest: nil, preparationFailureHandler: nil, trace: trace
        ) { status, _, _ in
            trace.record("completion")
            result = status
            finished.fulfill()
        }
        wait(for: [finished], timeout: 5)
        return result
    }
}
