//
//  RadarAPIHelperTests.swift
//  RadarSDKTests
//
//  Copyright © 2026 Radar Labs, Inc. All rights reserved.
//

import Foundation
import Testing

@testable import RadarSDK

actor RetryTestSession: RadarURLSessionProtocol {
    private let failures: [URLError.Code]
    private let statusCode: Int
    private let responseData: Data
    private var requests: [URLRequest] = []

    init(failures: [URLError.Code], responseData: Data = Data(), statusCode: Int = 200) {
        self.statusCode = statusCode
        self.failures = failures
        self.responseData = responseData
    }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        let attempt = requests.count
        requests.append(request)

        if attempt < failures.count {
            throw URLError(failures[attempt])
        }

        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: statusCode,
            httpVersion: nil,
            headerFields: nil
        )!

        return (responseData, response)
    }

    func recordedRequests() -> [URLRequest] {
        requests
    }
}

@Suite
struct RadarAPIHelperTests {

    @Test func networkErrorMessage_includesHost() {
        let error = URLError(.timedOut)
        let message = RadarAPIHelper.networkErrorMessage(host: "api.radar.io", error: error, elapsedMs: 1234)
        #expect(message.contains("host = api.radar.io"))
    }

    @Test func networkErrorMessage_nilHostShowsUnknown() {
        let error = URLError(.timedOut)
        let message = RadarAPIHelper.networkErrorMessage(host: nil, error: error, elapsedMs: 0)
        #expect(message.contains("host = unknown"))
    }

    @Test func networkErrorMessage_includesElapsedMs() {
        let error = URLError(.timedOut)
        let message = RadarAPIHelper.networkErrorMessage(host: "api.radar.io", error: error, elapsedMs: 5678)
        #expect(message.contains("elapsedMs = 5678"))
    }

    @Test func networkErrorMessage_timeout() {
        let error = URLError(.timedOut)
        let message = RadarAPIHelper.networkErrorMessage(host: "api.radar.io", error: error, elapsedMs: 0)
        #expect(message.contains("errorDomain = NSURLErrorDomain"))
        #expect(message.contains("errorCode = \(URLError.Code.timedOut.rawValue)"))
    }

    @Test func networkErrorMessage_dnsFailure() {
        let error = URLError(.cannotFindHost)
        let message = RadarAPIHelper.networkErrorMessage(host: "api.radar.io", error: error, elapsedMs: 0)
        #expect(message.contains("errorCode = \(URLError.Code.cannotFindHost.rawValue)"))
    }

    @Test func networkErrorMessage_sslFailure() {
        let error = URLError(.secureConnectionFailed)
        let message = RadarAPIHelper.networkErrorMessage(host: "api.radar.io", error: error, elapsedMs: 0)
        #expect(message.contains("errorCode = \(URLError.Code.secureConnectionFailed.rawValue)"))
    }

    @Test func networkErrorMessage_cannotConnect() {
        let error = URLError(.cannotConnectToHost)
        let message = RadarAPIHelper.networkErrorMessage(host: "api.radar.io", error: error, elapsedMs: 0)
        #expect(message.contains("errorCode = \(URLError.Code.cannotConnectToHost.rawValue)"))
    }

    @Test func networkErrorMessage_includesErrorDescription() {
        let error = URLError(.timedOut)
        let message = RadarAPIHelper.networkErrorMessage(host: "api.radar.io", error: error, elapsedMs: 0)
        #expect(message.contains("errorDescription ="))
        #expect(!message.contains("errorDescription = ;"))
    }

    @Test("A lost connection retries the same request")
    func lostConnectionReusesRequest() async throws {
        let session = RetryTestSession(failures: [.networkConnectionLost])
        let helper = RadarAPIHelper(session: session)
        let url = try #require(
            URL(string: "https://api-verified.radar.io/v1/reveal/risk")
        )

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data("encrypted-envelope".utf8)
        request.setValue("test-key", forHTTPHeaderField: "Authorization")

        _ = try await helper.retryingRequest(for: request)

        let requests = await session.recordedRequests()
        #expect(requests.count == 2)

        for sentRequest in requests {
            #expect(sentRequest.url == request.url)
            #expect(sentRequest.httpMethod == request.httpMethod)
            #expect(sentRequest.httpBody == request.httpBody)
            #expect(sentRequest.allHTTPHeaderFields == request.allHTTPHeaderFields)
        }
    }

    @Test("A second lost connection is propagated without another retry")
    func lostConnectionRetriesOnlyOnce() async throws {
        let session = RetryTestSession(
            failures: [.networkConnectionLost, .networkConnectionLost]
        )
        let helper = RadarAPIHelper(session: session)
        let url = try #require(URL(string: "https://api-verified.radar.io"))

        do {
            _ = try await helper.retryingRequest(for: URLRequest(url: url))
            Issue.record("Expected the second connection failure")
        } catch {
            #expect((error as? URLError)?.code == .networkConnectionLost)
        }

        let requests = await session.recordedRequests()
        #expect(requests.count == 2)
    }

    @Test(
        "Other network errors are propagated without retrying",
        arguments: [
            URLError.Code.timedOut,
            .cannotFindHost,
            .cannotConnectToHost,
            .secureConnectionFailed,
            .cancelled,
        ]
    )
    func otherNetworkErrorsDoNotRetry(code: URLError.Code) async throws {
        let session = RetryTestSession(failures: [code])
        let helper = RadarAPIHelper(session: session)
        let url = try #require(URL(string: "https://api-verified.radar.io"))

        do {
            _ = try await helper.retryingRequest(for: URLRequest(url: url))
            Issue.record("Expected the network error")
        } catch {
            #expect((error as? URLError)?.code == code)
        }

        let requests = await session.recordedRequests()
        #expect(requests.count == 1)
    }

    @Test("Request preparation runs before each transport attempt")
    func preparesEachAttempt() async throws {
        let session = RetryTestSession(failures: [.networkConnectionLost])
        let helper = RadarAPIHelper(session: session)
        let url = try #require(URL(string: "https://api-verified.radar.io"))

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("test-key", forHTTPHeaderField: "Authorization")

        var preparations = 0
        _ = try await helper.retryingRequest(for: request) { original in
            #expect(original.httpBody == nil)
            preparations += 1

            var prepared = original
            prepared.httpBody = Data("envelope-\(preparations)".utf8)
            return prepared
        }

        let requests = await session.recordedRequests()
        #expect(preparations == 2)
        #expect(requests.count == 2)
        guard requests.count == 2 else { return }

        #expect(requests[0].httpBody == Data("envelope-1".utf8))
        #expect(requests[1].httpBody == Data("envelope-2".utf8))

        for sent in requests {
            #expect(sent.url == request.url)
            #expect(sent.httpMethod == request.httpMethod)
            #expect(sent.allHTTPHeaderFields == request.allHTTPHeaderFields)
        }
    }

    @Test(
        "Preparation failure stops dispatch without another preparation",
        arguments: [1, 2]
    )
    func preparationFailureStopsDispatch(failingAttempt: Int) async throws {
        let session = RetryTestSession(failures: [.networkConnectionLost])
        let helper = RadarAPIHelper(session: session)
        let url = try #require(URL(string: "https://api-verified.radar.io"))
        var preparations = 0

        do {
            _ = try await helper.retryingRequest(
                for: URLRequest(url: url)
            ) { original in
                preparations += 1

                if preparations == failingAttempt {
                    // Even this error must not trigger a retry when preparation throws it.
                    throw URLError(.networkConnectionLost)
                }

                var prepared = original
                prepared.httpBody = Data("encrypted-envelope".utf8)
                return prepared
            }
            Issue.record("Expected preparation to fail")
        } catch {
            #expect((error as? URLError)?.code == .networkConnectionLost)
        }

        let requests = await session.recordedRequests()
        #expect(preparations == failingAttempt)
        #expect(requests.count == failingAttempt - 1)
    }
}

private final class TimeoutBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storedValue: TimeInterval

    init(_ value: TimeInterval) { storedValue = value }

    var value: TimeInterval {
        get { lock.withLock { storedValue } }
        set { lock.withLock { storedValue = newValue } }
    }
}

@Suite
struct RadarNetworkTimeoutTests {

    @Test(
        "Values that aren't valid fall back to the default, and others are clamped to 1...300",
        arguments: [
            (30, 30), (0, 10), (-5, 10), (.nan, 10), (.infinity, 10), (-.infinity, 10),
            (0.5, 1), (1, 1), (300, 300), (600, 300),
        ] as [(TimeInterval, TimeInterval)]
    )
    func effectiveTimeout(input: TimeInterval, expected: TimeInterval) {
        let options = RadarInitializeOptions()
        options.networkTimeoutInterval = input
        #expect(options.effectiveNetworkTimeoutInterval == expected)
    }

    @Test func helperSetsTheTimeoutOnEveryAttempt() async throws {
        // The helper exists before the options are stored, like `RadarAPIClient.shared` can.
        let timeout = TimeoutBox(30)
        let session = RetryTestSession(failures: [.networkConnectionLost])
        let helper = RadarAPIHelper(session: session, timeoutInterval: { timeout.value })
        let url = try #require(URL(string: "https://api.radar.io/v1/config"))

        // A prepared request that drops the timeout still gets it.
        _ = try await helper.retryingRequest(for: URLRequest(url: url)) { request in
            URLRequest(url: request.url!, timeoutInterval: 60)
        }

        timeout.value = 45
        _ = try await helper.retryingRequest(for: URLRequest(url: url))

        let timeouts = await session.recordedRequests().map(\.timeoutInterval)
        #expect(timeouts == [30, 30, 45])
    }
}

extension RadarAPIHelperTests {
    @Test func tracedRequestEndsOnceForInvalidURL() async {
        let helper = RadarAPIHelper(session: RetryTestSession(failures: []))
        let trace = RecordingTrace()

        await #expect(throws: URLError.self) {
            try await helper.request(method: "GET", url: "https://[", trace: trace)
        }
        #expect(trace.events == ["end ERROR_BAD_REQUEST"])
    }

    @Test func tracedRequestEndsOnceForInvalidJSON() async {
        let helper = RadarAPIHelper(session: RetryTestSession(failures: []))
        let trace = RecordingTrace()

        await #expect(throws: RadarError.self) {
            try await helper.request(method: "POST", url: "https://api.radar.io", body: ["value": Double.nan], trace: trace)
        }
        #expect(trace.events == ["end ERROR_BAD_REQUEST"])
    }

    @Test func tracedRequestUsesHTTPStatusForAnyBody() async throws {
        func check(_ code: Int, _ body: Data, _ expected: RadarStatus) async throws {
            let session = RetryTestSession(failures: [], responseData: body, statusCode: code)
            let trace = RecordingTrace()
            _ = try await RadarAPIHelper(session: session).request(method: "GET", url: "https://api.radar.io", trace: trace)
            #expect(trace.events == ["started", "end \(Radar.stringForStatus(expected))"])
        }

        try await check(204, Data(), .success)
        try await check(200, Data([0xff]), .success)
        try await check(401, Data(), .errorUnauthorized)
        try await check(422, Data(), .errorUnknown)
        try await check(400, Data(), .errorBadRequest)
        try await check(400, Data(#"{"meta":{"errorType":"unsupported_sdk_version"}}"#.utf8), .errorUnsupportedSDKVersion)
    }

    @Test func tracedRequestSendsTheTraceparentAndRecordsTheResend() async throws {
        let session = RetryTestSession(failures: [.networkConnectionLost], responseData: Data("{}".utf8))
        let helper = RadarAPIHelper(session: session)
        let trace = RecordingTrace()

        _ = try await helper.request(method: "GET", url: "https://api.radar.io/v1/config", trace: trace)

        #expect(trace.events == ["started", "resend 1", "end SUCCESS"])
        let requests = await session.recordedRequests()
        #expect(requests.count == 2)
        #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "traceparent") == trace.traceparent })
    }

    @Test func tracedRequestEndsTheTraceWithTheNetworkError() async throws {
        let helper = RadarAPIHelper(session: RetryTestSession(failures: [.timedOut]))
        let trace = RecordingTrace()

        await #expect(throws: URLError.self) {
            try await helper.request(method: "GET", url: "https://api.radar.io/v1/config", trace: trace)
        }

        #expect(trace.events == ["started", "network error"])
    }
}

extension RadarSerializedTests {
    @Suite struct RadarRequestTraceTests {
        @Test func missingKeyEndsTraceOnce() async {
            let key = RadarSettings.publishableKey
            defer { RadarSettings.publishableKey = key }
            RadarSettings.publishableKey = nil
            let helper = RadarAPIHelper(session: RetryTestSession(failures: []))
            let trace = RecordingTrace()

            await #expect(throws: RadarError.self) {
                try await helper.radarRequest(host: .defaultHost, method: "GET", url: "config", trace: trace)
            }
            #expect(trace.events == ["end ERROR_PUBLISHABLE_KEY"])
        }
    }
}

/// Records what `RadarAPIHelper` does with a request's trace.
final class RecordingTrace: NSObject, RequestTrace, @unchecked Sendable {
    let traceparent: String? = "00-0123456789abcdef0123456789abcdef-0123456789abcdef-01"
    private let lock = NSLock()
    private var recorded: [String] = []

    var events: [String] { lock.withLock { recorded } }

    private func record(_ event: String) { lock.withLock { recorded.append(event) } }

    private var waitNanos: UInt64 = 0
    var queueNanos: UInt64 { lock.withLock { waitNanos } }

    func requestStarted(url: String, headers: [AnyHashable: Any]?, queueNanos: UInt64) {
        lock.withLock { waitNanos = queueNanos }
        record("started")
    }
    func setResendCount(_ count: Int) { record("resend \(count)") }
    func end(networkError: NSError) { record("network error") }
    func end(status: RadarStatus) { record("end \(Radar.stringForStatus(status))") }
}
