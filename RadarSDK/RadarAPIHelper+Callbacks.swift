// The Objective-C client still needs callbacks while Swift callers use async/await.
// Keeping the callback code here lets us preserve the gap between track requests
// without making other Swift callers wait in the same queue.

import Foundation

// The Objective-C client and its test doubles both supply spans.
@objc(RadarAPIRequestTrace)
protocol RequestTrace: NSObjectProtocol {
    var traceparent: String? { get }
    @objc(requestStartedWithURL:headers:queueNanos:)
    func requestStarted(url: String, headers: [AnyHashable: Any]?, queueNanos: UInt64)
    func setResendCount(_ count: Int)
    @objc(endWithNetworkError:) func end(networkError: NSError)
    @objc(endWithStatus:) func end(status: RadarStatus)
}

extension RadarTraceSpan: RequestTrace {}

extension RadarAPIHelper {
    typealias Preparation = (URLRequest, NSErrorPointer) -> URLRequest?
    typealias Completion = (RadarStatus, [AnyHashable: Any]?, NSError?) -> Void

    @objc(requestWithMethod:url:headers:params:sleep:logPayload:extendedTimeout:completionHandler:)
    func request(  // swiftlint:disable:this function_parameter_count
        withMethod method: String, url: String, headers: [AnyHashable: Any]?, params: [AnyHashable: Any]?,
        sleep: Bool, logPayload: Bool, extendedTimeout: Bool, completionHandler: Completion?
    ) {
        request(
            withMethod: method, url: url, headers: headers, params: params, sleep: sleep, logPayload: logPayload,
            extendedTimeout: extendedTimeout, prepareRequest: nil, preparationFailureHandler: nil, trace: nil,
            completionHandler: completionHandler)
    }

    @objc(requestWithMethod:url:headers:params:sleep:logPayload:extendedTimeout:prepareRequest:preparationFailureHandler:completionHandler:)
    func request(  // swiftlint:disable:this function_parameter_count
        withMethod method: String, url: String, headers: [AnyHashable: Any]?, params: [AnyHashable: Any]?,
        sleep: Bool, logPayload: Bool, extendedTimeout: Bool, prepareRequest: Preparation?,
        preparationFailureHandler: ((NSError) -> Void)?, completionHandler: Completion?
    ) {
        request(
            withMethod: method, url: url, headers: headers, params: params, sleep: sleep, logPayload: logPayload,
            extendedTimeout: extendedTimeout, prepareRequest: prepareRequest, preparationFailureHandler: preparationFailureHandler,
            trace: nil, completionHandler: completionHandler)
    }

    @objc(requestWithMethod:url:headers:params:sleep:logPayload:extendedTimeout:prepareRequest:preparationFailureHandler:trace:completionHandler:)
    func request(  // swiftlint:disable:this function_parameter_count
        withMethod method: String, url: String, headers: [AnyHashable: Any]?, params: [AnyHashable: Any]?,
        sleep: Bool, logPayload: Bool, extendedTimeout: Bool, prepareRequest: Preparation?,
        preparationFailureHandler: ((NSError) -> Void)?, trace: RequestTrace?, completionHandler: Completion?
    ) {
        queue.yield(
            CallbackRequest(
                method: method, url: url, headers: headers, params: params, sleep: sleep, logPayload: logPayload,
                session: extendedTimeout ? extendedSession : session, prepare: prepareRequest,
                preparationFailure: preparationFailureHandler, trace: trace, completion: completionHandler))
    }

    static func makeQueue() -> AsyncStream<CallbackRequest>.Continuation {
        let (stream, continuation) = AsyncStream<CallbackRequest>.makeStream()
        Task {
            var lastTrack: Task<Void, Never>?
            for await job in stream {
                // Only tracks need a gap. Other requests can run while a track is in flight.
                if job.sleep { await lastTrack?.value }
                let task = job.start()
                if job.sleep { lastTrack = task }
            }
        }
        return continuation
    }

    private struct PreparationFailed: Error {}

    // The queue owns each request until it hands it to one task. Only the main actor calls the client back.
    struct CallbackRequest: @unchecked Sendable {
        let enqueued = DispatchTime.now().uptimeNanoseconds
        let method: String
        let url: String
        let headers: [AnyHashable: Any]?
        let params: [AnyHashable: Any]?
        let sleep: Bool
        let logPayload: Bool
        let session: RadarURLSessionProtocol
        let prepare: Preparation?
        let preparationFailure: ((NSError) -> Void)?
        let trace: RequestTrace?
        let completion: Completion?

        func start() -> Task<Void, Never>? {
            trace?.requestStarted(url: url, headers: headers, queueNanos: DispatchTime.now().uptimeNanoseconds - enqueued)
            let payload = logPayload ? "; params = \(RadarUtils.dictionaryToJson(params as? [String: Any]))" : ""
            let headerJSON = RadarUtils.dictionaryToJson(headers as? [String: Any])
            RadarLogger.shared.debug("📍 Radar API request | method = \(method); url = \(url); headers = \(headerJSON)\(payload)")
            guard let target = URL(string: url), let fields = (headers ?? [:]) as? [String: String] else {
                finish(.errorBadRequest, error: URLError(.badURL) as NSError)
                return nil
            }
            var request = URLRequest(url: target)
            request.httpMethod = method
            request.allHTTPHeaderFields = fields
            if let parent = trace?.traceparent { request.setValue(parent, forHTTPHeaderField: "traceparent") }
            if let params { request.httpBody = Self.body(params) }
            let start = Date()
            guard let first = prepared(request) else { return nil }
            let original = request
            return Task {
                do {
                    let (data, response) = try await RadarAPIHelper.send(first, session: session) {
                        RadarLogger.shared.debug("📍 Radar API retrying after lost connection | url = \(url)")
                        trace?.setResendCount(1)
                        guard let retry = prepared(original) else { throw PreparationFailed() }
                        return retry
                    }
                    receive(data, response: response, latency: -start.timeIntervalSinceNow)
                } catch is PreparationFailed {
                    return
                } catch {
                    trace?.end(networkError: error as NSError)
                    let message = RadarAPIHelper.networkErrorMessage(host: target.host, error: error, elapsedMs: Int(-start.timeIntervalSinceNow * 1000))
                    Task { @MainActor in
                        RadarLogger.shared.log(level: .error, message: message, type: .sdkError)
                        completion?(.errorNetwork, nil, error as NSError)
                    }
                }
                if sleep { try? await Task.sleep(nanoseconds: 1_000_000_000) }
            }
        }

        private func prepared(_ request: URLRequest) -> URLRequest? {
            guard let prepare else { return request }
            var error: NSError?
            if let result = prepare(request, &error), error == nil { return result }
            let failure = error ?? NSError(domain: "RadarRequestPreparation", code: 0)
            trace?.end(status: .errorBadRequest)
            Task { @MainActor in
                if let preparationFailure { preparationFailure(failure) } else { completion?(.errorBadRequest, nil, failure) }
            }
            return nil
        }

        private static func body(_ params: [AnyHashable: Any]) -> Data? {
            var body = params
            // Time spent in the queue counts toward the age of each location.
            let now = Int64(Date().timeIntervalSince1970 * 1000)
            if body["updatedAtMsDiff"] != nil, let location = body["locationMs"] as? NSNumber {
                body["updatedAtMsDiff"] = now - location.int64Value
            }
            if let replays = body["replays"] as? [[String: Any]] {
                body["replays"] = replays.map { replay in
                    var updated = replay
                    if let location = replay["locationMs"] as? NSNumber {
                        updated["updatedAtMsDiff"] = now - location.int64Value
                    }
                    return updated
                }
            }
            return RadarUtils.jsonData(body as NSDictionary)
        }

        private func receive(_ data: Data, response: URLResponse, latency: TimeInterval) {
            do {
                guard let body = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    return finish(.errorServer)
                }
                guard let code = (response as? HTTPURLResponse)?.statusCode else { return finish(.errorUnknown) }
                let replays = (params?["replays"] as? [Any]).map { "; replays = \($0.count)" } ?? ""
                RadarLogger.shared.debug("📍 Radar API response | method = \(method); url = \(url); statusCode = \(code); latency = \(latency)\(replays); res = \(RadarUtils.dictionaryToJson(body))")
                finish(Self.status(code, body: body), body: body)
            } catch {
                finish(.errorServer, error: error as NSError)
            }
        }

        private func finish(_ status: RadarStatus, body: sending [String: Any]? = nil, error: NSError? = nil) {
            trace?.end(status: status)
            Task { @MainActor in completion?(status, body, error) }
        }

        private static func status(_ code: Int, body: [String: Any]) -> RadarStatus {
            if code == 400, let meta = body["meta"] as? [String: Any], meta["errorType"] as? String == "unsupported_sdk_version" {
                return .errorUnsupportedSDKVersion
            }
            return switch code {
            case 200..<400: .success
            case 400: .errorBadRequest
            case 401: .errorUnauthorized
            case 402: .errorPaymentRequired
            case 403: .errorForbidden
            case 404: .errorNotFound
            case 429: .errorRateLimit
            case 500..<600: .errorServer
            default: .errorUnknown
            }
        }
    }
}
