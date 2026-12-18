//
//  RadarAPIHelper.swift
//  RadarSDK
//
//  Copyright © 2025 Radar Labs, Inc. All rights reserved.
//

import Foundation

protocol RadarURLSessionProtocol: Sendable {
    func data(for request: URLRequest) async throws -> (Data, URLResponse)
}
extension URLSession: RadarURLSessionProtocol {}

@objc(RadarAPIHelper)
final class RadarAPIHelper: NSObject, Sendable {
    private let sessionProvider: @Sendable () -> RadarURLSessionProtocol
    var session: RadarURLSessionProtocol { sessionProvider() }

    // The shared client may exist before the app sets its timeout.
    private let timeoutInterval: @Sendable () -> TimeInterval

    init(
        session: RadarURLSessionProtocol? = nil,
        timeoutInterval: @escaping @Sendable () -> TimeInterval = { RadarSettings.networkTimeoutInterval }
    ) {
        let fixedSession = session ?? Self.makeSession(.default, timeout: RadarInitializeOptions.maxNetworkTimeoutInterval)
        sessionProvider = { fixedSession }
        self.timeoutInterval = timeoutInterval
    }

    private override convenience init() {
        self.init(standardSession: nil)
    }

    @objc(initWithStandardSession:)
    convenience init(standardSession: URLSession?) {
        if let standardSession {
            self.init(session: standardSession)
        } else {
            self.init(replay: false)
        }
    }

    // Track replay uploads many locations in one request, so it gets its own helper with a longer timeout.
    @objc(extendedTimeoutHelper)
    static func extendedTimeout() -> RadarAPIHelper {
        RadarAPIHelper(replay: true)
    }

    private init(replay: Bool) {
        let cache = CallbackSessionCache()
        let timeout: @Sendable () -> TimeInterval = { RadarSettings.networkTimeoutInterval * (replay ? 2.5 : 1) }
        timeoutInterval = timeout
        sessionProvider = { cache.session(timeout: timeout(), replay: replay) }
    }

    func retryingRequest(
        for request: URLRequest,
        prepareRequest: ((URLRequest) throws -> URLRequest)? = nil,
        trace: RequestTrace? = nil
    ) async throws -> (Data, URLResponse) {
        let timeout = timeoutInterval()
        // Set after `prepareRequest`, so a prepared request can't drop the timeout.
        func requestForAttempt() throws -> URLRequest {
            var attempt = try prepareRequest?(request) ?? request
            attempt.timeoutInterval = timeout
            return attempt
        }

        return try await Self.send(try requestForAttempt(), session: session) {
            trace?.setResendCount(1)
            return try requestForAttempt()
        }
    }

    static func send(
        _ firstRequest: URLRequest, session: RadarURLSessionProtocol, retry: () throws -> URLRequest
    ) async throws -> (Data, URLResponse) {
        do {
            return try await session.data(for: firstRequest)
        } catch {
            guard let error = error as? URLError,
                error.code == .networkConnectionLost
            else {
                throw error
            }

            let retryRequest = try retry()
            return try await session.data(for: retryRequest)
        }
    }

    func request(
        method: String,
        url: String,
        query: [URLQueryItem] = [],
        headers: [String: String] = [:],
        body: [String: Any?] = [:],
        prepareRequest: ((URLRequest) throws -> URLRequest)? = nil,
        trace: RequestTrace? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        return try await request(
            method: method,
            url: url,
            query: query,
            headers: headers,
            body: try Self.jsonBody(body, method: method, trace: trace),
            prepareRequest: prepareRequest,
            trace: trace
        )
    }

    /// Sends `body` as is, for callers that encode it themselves. `trace` is the request's client span: the request
    /// sends its traceparent, and the span ends before this returns or throws.
    func request(
        method: String,
        url: String,
        query: [URLQueryItem] = [],
        headers: [String: String] = [:],
        body: Data?,
        prepareRequest: ((URLRequest) throws -> URLRequest)? = nil,
        trace: RequestTrace? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        guard var urlComponents = URLComponents(string: url) else {
            trace?.end(status: .errorBadRequest)
            throw URLError(.badURL)
        }
        if !query.isEmpty {
            urlComponents.queryItems = query
            // URLComponents leaves + as is, and the server reads it as a space.
            urlComponents.percentEncodedQuery = urlComponents.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        }
        guard let url = urlComponents.url else {
            trace?.end(status: .errorBadRequest)
            throw URLError(.badURL)
        }

        var request = URLRequest(url: url)
        request.httpMethod = method

        headers.forEach { key, value in
            request.addValue(value, forHTTPHeaderField: key)
        }

        request.httpBody = body
        if let traceparent = trace?.traceparent {
            request.setValue(traceparent, forHTTPHeaderField: "traceparent")
        }
        // Async requests don't wait in a queue.
        trace?.requestStarted(url: url.absoluteString, headers: request.allHTTPHeaderFields, queueNanos: 0)

        let startTime = Date()
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await retryingRequest(
                for: request,
                prepareRequest: prepareRequest,
                trace: trace
            )
        } catch {
            // URLSession fails with URLError. Any other error comes from prepareRequest, as in the callback path.
            if error is URLError { trace?.end(networkError: error as NSError) } else { trace?.end(status: .errorBadRequest) }
            let elapsedMs = Int(Date().timeIntervalSince(startTime) * 1000)
            RadarLogger.shared.log(
                level: .error,
                message: RadarAPIHelper.networkErrorMessage(host: urlComponents.host, error: error, elapsedMs: elapsedMs),
                type: .sdkError
            )
            throw error
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            trace?.end(status: .errorUnknown)
            throw URLError(.badServerResponse)
        }
        trace?.end(status: Self.responseError(httpResponse.statusCode, data: data)?.status ?? .success)
        return (data, httpResponse)
    }

    /// Adds the standard Radar headers. `publishableKey` overrides the current key, for callers that must
    /// authenticate with the key they read earlier (e.g. traces).
    func addRadarHeaders(_ headers: [String: String], publishableKey: String? = nil, trace: RequestTrace? = nil) async throws -> [String: String] {
        guard let publishableKey = publishableKey ?? RadarSettings.publishableKey else {
            trace?.end(status: .errorPublishableKey)
            throw RadarError(status: .errorPublishableKey)
        }

        return Self.commonHeaders(headers, publishableKey: publishableKey, deviceOS: RadarUtils.deviceOSVersion)
    }

    static func commonHeaders(_ headers: [String: String], publishableKey: String, deviceOS: String) -> [String: String] {
        var headers = headers
        headers["Authorization"] = publishableKey
        headers["Content-Type"] = "application/json"
        headers["X-Radar-Config"] = "true"
        headers["X-Radar-Device-Make"] = RadarUtils.deviceMake
        headers["X-Radar-Device-Model"] = RadarUtils.deviceModel
        headers["X-Radar-Device-OS"] = deviceOS
        headers["X-Radar-Device-Type"] = RadarUtils.deviceType
        headers["X-Radar-SDK-Version"] = RadarUtils.sdkVersion
        headers["X-Radar-Mobile-Origin"] = Bundle.main.bundleIdentifier
        headers["X-Radar-Network-Type"] = RadarUtils.networkType.rawValue
        headers["X-Radar-App-Info"] = RadarUtils.escapeNonAsciiCharacters(RadarUtils.dictionaryToJson(RadarUtils.appInfo))
        if let product = RadarSettings.product {
            headers["X-Radar-Product"] = product
        }

        return headers
    }

    enum RadarHost {
        case defaultHost
        case verifiedHost
        case verifiedSecondaryHost
    }
    func radarRequest(
        host: RadarHost,
        method: String,
        url: String,
        query: [URLQueryItem] = [],
        headers: [String: String] = [:],
        body: [String: Any?] = [:],
        prepareRequest: ((URLRequest) throws -> URLRequest)? = nil,
        trace: RequestTrace? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        return try await radarRequest(
            host: host,
            method: method,
            url: url,
            query: query,
            headers: headers,
            body: try Self.jsonBody(body, method: method, trace: trace),
            prepareRequest: prepareRequest,
            trace: trace
        )
    }

    /// Sends `body` as is, for callers that encode it themselves.
    func radarRequest(
        host: RadarHost,
        method: String,
        url: String,
        query: [URLQueryItem] = [],
        headers: [String: String] = [:],
        body: Data?,
        // nil uses the current key. Trace uploads pass the key that selected the batch, so a key change
        // before the upload can't send one project's spans under another project's key.
        publishableKey: String? = nil,
        prepareRequest: ((URLRequest) throws -> URLRequest)? = nil,
        trace: RequestTrace? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let hostUrl =
            switch host {
            case .defaultHost:
                RadarSettings.host
            case .verifiedHost:
                RadarSettings.verifiedHost
            case .verifiedSecondaryHost:
                RadarSettings.defaultVerifiedHostSecondary
            }

        let headers = try await addRadarHeaders(headers, publishableKey: publishableKey, trace: trace)
        let url = "\(hostUrl)/v1/\(url)"

        return try await request(
            method: method,
            url: url,
            query: query,
            headers: headers,
            body: body,
            prepareRequest: prepareRequest,
            trace: trace
        )
    }

    func radarRequest(method: String, url: String, query: [URLQueryItem] = [], headers: [String: String] = [:], body: [String: Any?] = [:]) async throws -> (Data, HTTPURLResponse) {
        return try await radarRequest(host: .defaultHost, method: method, url: url, query: query, headers: headers, body: body)
    }

    func radarVerifiedRequest(method: String, url: String, query: [URLQueryItem] = [], headers: [String: String] = [:], body: [String: Any?] = [:]) async throws -> (Data, HTTPURLResponse) {
        let headers = try await addRadarHeaders(headers)
        let url = "\(RadarSettings.verifiedHost)/v1/\(url)"

        let (data, response) = try await request(method: method, url: url, query: query, headers: headers, body: body)

        return (data, response)
    }

    /// JSON for a non-empty body on a method that takes one, otherwise nil.
    private static func jsonBody(_ body: [String: Any?], method: String, trace: RequestTrace?) throws -> Data? {
        guard !body.isEmpty, method == "POST" || method == "PUT" || method == "PATCH" else { return nil }
        do {
            // Invalid values can raise an Objective-C exception that Swift cannot catch.
            guard JSONSerialization.isValidJSONObject(body) else { throw RadarError(status: .errorBadRequest) }
            return try JSONSerialization.data(withJSONObject: body, options: [])
        } catch {
            trace?.end(status: .errorBadRequest)
            throw error
        }
    }

    static func networkErrorMessage(host: String?, error: Error, elapsedMs: Int) -> String {
        let nsError = error as NSError
        return "Network error | host = \(host ?? "unknown"); errorDomain = \(nsError.domain); errorCode = \(nsError.code); errorDescription = \(nsError.localizedDescription); elapsedMs = \(elapsedMs)"
    }
}

extension RadarAPIHelper {
    static func responseError(_ code: Int, data: Data) -> RadarError? {
        // Only a 400 response needs a body to tell an unsupported SDK from other bad requests.
        guard code == 400 else { return responseError(code, body: [:]) }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        return responseError(code, body: body ?? [:])
    }

    static func responseError(_ code: Int, body: [String: Any]) -> RadarError? {
        if code == 400, let meta = body["meta"] as? [String: Any], meta["errorType"] as? String == "unsupported_sdk_version" {
            return RadarError(
                status: .errorUnsupportedSDKVersion,
                message: meta["message"] as? String ?? "Unsupported SDK version"
            )
        }
        return switch code {
        case 200..<400: nil
        case 400: RadarError(status: .errorBadRequest, message: "Bad request")
        case 401: RadarError(status: .errorUnauthorized, message: "Unauthorized")
        case 402: RadarError(status: .errorPaymentRequired, message: "Payment required")
        case 403: RadarError(status: .errorForbidden, message: "Forbidden")
        case 404: RadarError(status: .errorNotFound, message: "Not found")
        case 429: RadarError(status: .errorRateLimit, message: "Ratelimited")
        case 500..<600: RadarError(status: .errorServer, message: "Server error")
        default: RadarError(status: .errorUnknown)
        }
    }
}

private extension RadarAPIHelper {
    // A session keeps its resource timeout for life. Requests can start on different threads,
    // so they need one lock to share a session until the app changes the timeout.
    final class CallbackSessionCache: @unchecked Sendable {
        private let lock = NSLock()
        private var current: (timeout: TimeInterval, session: URLSession)?

        func session(timeout: TimeInterval, replay: Bool) -> URLSession {
            lock.withLock {
                if let current, current.timeout == timeout {
                    return current.session
                }
                let session = RadarAPIHelper.makeSession(replay ? .default : .ephemeral, timeout: timeout)
                current = (timeout, session)
                return session
            }
        }
    }

    static func makeSession(_ configuration: URLSessionConfiguration, timeout: TimeInterval) -> URLSession {
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        return URLSession(configuration: configuration)
    }
}
