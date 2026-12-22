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

// Swift's view of `RadarAPIRequesting` in RadarAPIHelper.h, which Swift in the framework can't import. The client
// sends its callback requests through it, so tests can replace the helper with a mock.
protocol APIRequesting: AnyObject {
    // swiftlint:disable:next function_parameter_count
    func request(
        withMethod method: String, url: String, headers: [AnyHashable: Any]?, params: [AnyHashable: Any]?,
        logPayload: Bool, completionHandler: RadarAPIHelper.Completion?)

    // swiftlint:disable:next function_parameter_count
    func request(
        withMethod method: String, url: String, headers: [AnyHashable: Any]?, params: [AnyHashable: Any]?,
        logPayload: Bool, prepareRequest: RadarAPIHelper.Preparation?,
        preparationFailureHandler: ((NSError) -> Void)?, trace: RequestTrace?,
        completionHandler: RadarAPIHelper.Completion?)
}

extension RadarAPIHelper: APIRequesting {}

extension RadarAPIHelper {
    typealias Preparation = (URLRequest, NSErrorPointer) -> URLRequest?
    typealias Completion = (RadarStatus, [AnyHashable: Any]?, NSError?) -> Void

    @objc(requestWithMethod:url:headers:params:logPayload:completionHandler:)
    func request(  // swiftlint:disable:this function_parameter_count
        withMethod method: String, url: String, headers: [AnyHashable: Any]?, params: [AnyHashable: Any]?,
        logPayload: Bool, completionHandler: Completion?
    ) {
        request(
            withMethod: method, url: url, headers: headers, params: params, logPayload: logPayload,
            prepareRequest: nil, preparationFailureHandler: nil, trace: nil,
            completionHandler: completionHandler)
    }

    @objc(requestWithMethod:url:headers:params:logPayload:prepareRequest:preparationFailureHandler:completionHandler:)
    func request(  // swiftlint:disable:this function_parameter_count
        withMethod method: String, url: String, headers: [AnyHashable: Any]?, params: [AnyHashable: Any]?,
        logPayload: Bool, prepareRequest: Preparation?,
        preparationFailureHandler: ((NSError) -> Void)?, completionHandler: Completion?
    ) {
        request(
            withMethod: method, url: url, headers: headers, params: params, logPayload: logPayload,
            prepareRequest: prepareRequest, preparationFailureHandler: preparationFailureHandler,
            trace: nil, completionHandler: completionHandler)
    }

    @objc(requestWithMethod:url:headers:params:logPayload:prepareRequest:preparationFailureHandler:trace:completionHandler:)
    func request(  // swiftlint:disable:this function_parameter_count
        withMethod method: String, url: String, headers: [AnyHashable: Any]?, params: [AnyHashable: Any]?,
        logPayload: Bool, prepareRequest: Preparation?,
        preparationFailureHandler: ((NSError) -> Void)?, trace: RequestTrace?, completionHandler: Completion?
    ) {
        let job = CallbackRequest(
            method: method, url: url, headers: headers, params: params, logPayload: logPayload,
            session: session, prepare: prepareRequest,
            preparationFailure: preparationFailureHandler, trace: trace, completion: completionHandler)
        // Build and send the request off the caller's thread, which is usually main.
        Task { await job.start() }
    }

    private struct PreparationFailed: Error {}

    // One task owns each request. Only the main actor calls the client back.
    struct CallbackRequest: @unchecked Sendable {
        let enqueued = DispatchTime.now().uptimeNanoseconds
        let method: String
        let url: String
        let headers: [AnyHashable: Any]?
        let params: [AnyHashable: Any]?
        let logPayload: Bool
        let session: RadarURLSessionProtocol
        let prepare: Preparation?
        let preparationFailure: ((NSError) -> Void)?
        let trace: RequestTrace?
        let completion: Completion?

        func start() async {
            trace?.requestStarted(url: url, headers: headers, queueNanos: DispatchTime.now().uptimeNanoseconds - enqueued)
            let payload = logPayload ? "; params = \(RadarUtils.dictionaryToJson(params as? [String: Any]))" : ""
            let headerJSON = RadarUtils.dictionaryToJson(headers as? [String: Any])
            RadarLogger.shared.debug("📍 Radar API request | method = \(method); url = \(url); headers = \(headerJSON)\(payload)")
            guard let target = URL(string: url), let fields = (headers ?? [:]) as? [String: String] else {
                finish(.errorBadRequest, error: URLError(.badURL) as NSError)
                return
            }
            var request = URLRequest(url: target)
            request.httpMethod = method
            request.allHTTPHeaderFields = fields
            if let parent = trace?.traceparent { request.setValue(parent, forHTTPHeaderField: "traceparent") }
            if let params { request.httpBody = Self.body(params) }
            let start = Date()
            guard let first = prepared(request) else { return }
            let original = request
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
            // Time spent in the track queue counts toward the age of each location.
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
                finish(RadarAPIHelper.responseError(code, body: body)?.status ?? .success, body: body)
            } catch {
                finish(.errorServer, error: error as NSError)
            }
        }

        private func finish(_ status: RadarStatus, body: sending [String: Any]? = nil, error: NSError? = nil) {
            trace?.end(status: status)
            Task { @MainActor in completion?(status, body, error) }
        }

    }
}
