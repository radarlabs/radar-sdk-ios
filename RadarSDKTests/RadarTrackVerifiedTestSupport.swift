import CoreLocation
import XCTest

@testable import RadarSDK

// Transfers one immutable test callback to main; it is invoked only once there.
private final class TrackTestCallback: @unchecked Sendable {
    let invoke: () -> Void
    init(_ invoke: @escaping () -> Void) { self.invoke = invoke }
}

// Not final: RadarTrackVerifiedManagerTests subclasses it to answer /config per host.
class MainQueueAPIHelperMock: RadarAPIHelperMock {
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
        assertRequest: RadarAPIRequestAssertion?,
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
        // Only the sealed body reaches the mocked response, so App Attest headers aren't needed here.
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

/// The shared state that the trackVerified tests change: the API helper of the shared API client, the publishable key,
/// and anonymous tracking.
struct TrackVerifiedTestState {
    let restore: () -> Void

    /// Saves the state. Call `restore()` to put it back.
    static func install() -> TrackVerifiedTestState {
        let client = RadarAPIClient.sharedInstance()
        let apiHelper = client.apiHelper
        let permissionsHelper = client.permissionsHelper
        let publishableKey = RadarSettings.publishableKey
        let anonymousTrackingEnabled = RadarSettings.anonymousTrackingEnabled
        return TrackVerifiedTestState {
            client.apiHelper = apiHelper
            client.permissionsHelper = permissionsHelper
            RadarSettings.publishableKey = publishableKey
            RadarSettings.anonymousTrackingEnabled = anonymousTrackingEnabled
        }
    }
}

/// Transfers one trackVerified status to the test; the manager calls it only once.
private final class TrackVerifiedContinuation: @unchecked Sendable {
    let resume: (RadarStatus) -> Void
    init(_ resume: @escaping (RadarStatus) -> Void) { self.resume = resume }
}

extension ObjCVerificationManager {
    /// Sets the location manager and the fraud SDK that trackVerified uses on this instance. A nil `fraudSDK` makes
    /// payload preparation fail as it does without a compatible fraud SDK.
    func inject(locationManager: RadarLocationManager, fraudSDK: RadarSDKFraud?) {
        instance.setValue(locationManager, forKey: "trackVerifiedLocationManager")
        let factory: @convention(block) ([String: Any]) -> NSObject = { options in
            RadarTrackVerifiedRequestPreparer(fraudSDK: fraudSDK, options: options)
        }
        instance.setValue(factory as AnyObject, forKey: "requestPreparerFactory")
    }

    /// Removes what `inject` set.
    func removeInjection() {
        instance.setValue(nil, forKey: "trackVerifiedLocationManager")
        instance.setValue(nil, forKey: "requestPreparerFactory")
    }

    /// Calls the internal `trackVerifiedWithOptions:linkStepUp:completionHandler:` with the default options and `level`,
    /// and returns the status.
    @MainActor
    @discardableResult
    func trackVerified(level: RadarVerificationLevel, linkStepUp: Bool) async -> RadarStatus {
        let options = RadarTrackVerifiedOptions()
        options.verificationLevel = level
        return await withCheckedContinuation { continuation in
            let callback = TrackVerifiedContinuation { status in
                continuation.resume(returning: status)
            }
            (instance as AnyObject).trackVerified(with: options, linkStepUp: linkStepUp) { status, _ in
                callback.resume(status)
            }
        }
    }
}
