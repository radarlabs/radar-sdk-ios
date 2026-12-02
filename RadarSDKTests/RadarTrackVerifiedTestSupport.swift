import CoreLocation
import XCTest

@testable import RadarSDK

// Transfers one immutable test callback to main; it is invoked only once there.
private final class TrackTestCallback: @unchecked Sendable {
    let invoke: () -> Void
    init(_ invoke: @escaping () -> Void) { self.invoke = invoke }
}

private final class TrackResultCallback: @unchecked Sendable {
    let invoke: RadarTrackAPICompletionHandler
    init(_ invoke: @escaping RadarTrackAPICompletionHandler) { self.invoke = invoke }
}

final class MainQueueAPIHelperMock: RadarAPIHelperMock {
    /// Called with the URL of each request before the response. Use it to change SDK state while a request is in flight.
    var onRequest: ((String) -> Void)?

    override func request(
        withMethod method: String,
        url: String,
        headers: [AnyHashable: Any]?,
        params: [AnyHashable: Any]?,
        sleep: Bool,
        logPayload: Bool,
        extendedTimeout: Bool,
        prepareRequest: RadarAPIRequestPreparation?,
        preparationFailureHandler: ((Error) -> Void)?,
        trace: (any RadarAPIRequestTrace)?,
        completionHandler: RadarAPICompletionHandler?
    ) {
        onRequest?(url)
        guard prepareRequest != nil else {
            super.request(
                withMethod: method, url: url, headers: headers, params: params, sleep: sleep, logPayload: logPayload,
                extendedTimeout: extendedTimeout, prepareRequest: nil, preparationFailureHandler: preparationFailureHandler,
                trace: trace, completionHandler: completionHandler)
            return
        }
        do {
            let headers = Self.headers(headers, tracedBy: trace)
            var request = URLRequest(url: try XCTUnwrap(URL(string: url)))
            request.httpMethod = method
            request.allHTTPHeaderFields = headers as? [String: String]
            if let params {
                request.httpBody = try JSONSerialization.data(withJSONObject: params)
            }
            var preparedParams = params
            if let prepareRequest {
                var error: NSError?
                let prepared = prepareRequest(request, &error)
                if let error { throw error }
                let preparedRequest = try XCTUnwrap(prepared)
                let body = try XCTUnwrap(preparedRequest.httpBody)
                preparedParams = try JSONSerialization.jsonObject(with: body) as? [AnyHashable: Any]
            }
            self.request(
                withMethod: method, url: url, headers: headers, params: preparedParams,
                sleep: sleep, logPayload: logPayload, extendedTimeout: extendedTimeout
            ) { status, response, error in
                trace?.end(with: status)
                completionHandler?(status, response, error)
            }
        } catch {
            trace?.end(with: .errorBadRequest)
            let callback = TrackTestCallback {
                preparationFailureHandler?(error)
            }
            DispatchQueue.main.async { callback.invoke() }
        }
    }

    override func request(
        withMethod method: String,
        url: String,
        headers: [AnyHashable: Any]?,
        params: [AnyHashable: Any]?,
        sleep: Bool,
        logPayload: Bool,
        extendedTimeout: Bool,
        completionHandler: RadarAPICompletionHandler?
    ) {
        // Match the real helper's main-thread callback contract after async encryption.
        super.request(
            withMethod: method, url: url, headers: headers, params: params,
            sleep: sleep, logPayload: logPayload, extendedTimeout: extendedTimeout
        ) { status, response, error in
            let callback = TrackTestCallback { completionHandler?(status, response, error) }
            DispatchQueue.main.async { callback.invoke() }
        }
    }
}
extension RadarVerifiedHostOverrideTests {
    func makeTrackPreparer(
        instance: NSObject?,
        options: [String: Any] = [:]
    ) throws -> RadarTrackVerifiedRequestPreparer {
        let fraudSDK: RadarSDKFraud?
        if let instance {
            fraudSDK = try XCTUnwrap(RadarSDKFraud(instance: instance))
        } else {
            fraudSDK = nil
        }
        return RadarTrackVerifiedRequestPreparer(fraudSDK: fraudSDK, options: options)
    }

    // Callers cancel the returned task once their wait ends. A wait that times out leaves the
    // task running, and it would otherwise send its track through whichever API helper a later
    // test has installed on the shared client.
    func trackForEncryptionTest(
        _ preparer: RadarTrackVerifiedRequestPreparer,
        secondary: Bool = false,
        completion: @escaping RadarTrackAPICompletionHandler
    ) -> Task<Void, Never> {
        // Collect before the API call, as the verification manager now does.
        // This helper exercises the collector/API boundary, not location acquisition.
        let callback = TrackResultCallback(completion)
        return Task { @MainActor in
            guard RadarSettings.publishableKey != nil else {
                callback.invoke(.errorPublishableKey, nil, nil, nil, nil, nil, nil)
                return
            }
            let (status, payload, error) = await preparer.preparePayload()
            // Cancellation and this check both run on the main actor, so a cancelled task
            // never reaches the shared API client.
            guard !Task.isCancelled else { return }
            guard status == .success, let payload, error == nil else {
                callback.invoke(status == .success ? .errorUnknown : status, nil, nil, nil, nil, nil, nil)
                return
            }

            RadarTrackTestBridge.track(
                withPreparedPayload: payload, verified: true, secondary: secondary,
                completion: callback.invoke
            )
        }
    }
}

final class TrackRetryTransportState: @unchecked Sendable {
    private let lock = NSLock()
    private var failures: [URLError.Code] = []
    private var requests: [URLRequest] = []

    func reset(failures: [URLError.Code]) {
        lock.lock()
        defer { lock.unlock() }
        self.failures = failures
        requests = []
    }

    func record(_ request: URLRequest) -> URLError.Code? {
        lock.lock()
        defer { lock.unlock() }
        let attempt = requests.count
        requests.append(request)
        return attempt < failures.count ? failures[attempt] : nil
    }

    func recordedRequests() -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }
}

final class TrackRetryProtocol: URLProtocol {
    static let state = TrackRetryTransportState()

    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var captured = request
        if captured.httpBody == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 {
                    if count < 0 { XCTFail("Unable to read test request body") }
                    break
                }
                data.append(contentsOf: buffer.prefix(count))
            }
            captured.httpBody = data
        }
        if let code = Self.state.record(captured) {
            client?.urlProtocol(self, didFailWithError: URLError(code))
            return
        }
        // A real server response ends transport retries. Use an error response to avoid
        // unrelated success-path state updates and log flushing in this transport test.
        guard let url = request.url,
            let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: nil, headerFields: nil)
        else {
            XCTFail("Invalid intercepted request URL")
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

final class VerifiedFailureDelegate: NSObject, RadarDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var failures: [RadarStatus] = []

    func didFail(status: RadarStatus) {
        lock.lock()
        defer { lock.unlock() }
        failures.append(status)
    }

    var recordedStatuses: [RadarStatus] {
        lock.lock()
        defer { lock.unlock() }
        return failures
    }
}

func makeCollectedFraudInstance(result: [String: Any]?) -> MockCollectingFraudInstance {
    MockCollectingFraudInstance(result: [
        "preparedPayload": MockPreparedFraudPayloadInstance(result: result)
    ])
}
