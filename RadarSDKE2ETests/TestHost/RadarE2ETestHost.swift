import CoreLocation
import UIKit

@main
final class RadarE2ETestHost: UIResponder, UIApplicationDelegate {
    /// A UI test always names a scenario. A launch without one is normally the system relaunching a killed host, where no scene connects. Opening the host by hand after a run does the same.
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        if ProcessInfo.processInfo.environment[RadarE2EEnvironment.scenario] == nil {
            RadarE2ESDK.initializeFromLastRun()
        }
        return true
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(name: nil, sessionRole: connectingSceneSession.role)
        configuration.delegateClass = TestHostSceneDelegate.self
        return configuration
    }
}

private final class TestHostSceneDelegate: UIResponder, UIWindowSceneDelegate, CLLocationManagerDelegate {
    /// How long to wait for an authorization change once the Always prompt closes. Choosing Change to Always Allow can reactivate the scene before the change arrives.
    private static let alwaysPromptClosedGraceSeconds = 1
    /// How long to wait for any answer to the Always prompt before running with the permission the app has.
    private static let alwaysPromptTimeoutSeconds = 15

    private struct RequestedRun {
        let scenario: RadarE2EScenario
        let permission: RadarE2EPermissionRequest
        let form: RadarE2ETrackOnceForm
        let trackingForm: RadarE2ETrackingForm
    }

    var window: UIWindow?
    private var resultLabel: UILabel?
    private var requestedRun: RequestedRun?
    private var requestedAlways = false
    private var runStarted = false
    /// The driver, once `start(_:)` has created it. Commands go to it.
    private var sdk: RadarE2ESDK?
    private var permissionFlow = RadarE2EPermissionFlow()
    private var reaskTask: Task<Void, Never>?
    private let launchedAt = ProcessInfo.processInfo.systemUptime
    private lazy var locationManager = CLLocationManager()

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        let window = UIWindow(windowScene: windowScene)
        let controller = UIViewController()
        window.rootViewController = controller
        let environment = ProcessInfo.processInfo.environment
        if let scenarioName = environment[RadarE2EEnvironment.scenario] {
            resultLabel = addResultLabel(to: controller)
            do {
                requestedRun = try Self.parseRun(
                    scenarioName: scenarioName, permissionName: environment[RadarE2EEnvironment.permissionRequest],
                    formJSON: environment[RadarE2EEnvironment.trackOnceForm], trackingFormJSON: environment[RadarE2EEnvironment.trackingForm])
                record("sceneConnected")
            } catch {
                show(.failed(error.localizedDescription))
            }
        }
        window.makeKeyAndVisible()
        self.window = window
    }

    func sceneDidBecomeActive(_ scene: UIScene) {
        guard requestedRun != nil, !runStarted else { return }
        record("sceneActive \(Self.name(of: scene.activationState))")
        locationManager.delegate = self
        if requestedAlways {
            // The scene becomes active again when the Always prompt closes. Keep Only While Using leaves the status unchanged, so no authorization change follows.
            startIfStillWaiting(afterSeconds: Self.alwaysPromptClosedGraceSeconds)
        }
        advance()
    }

    /// Runs each command a UI test opened the host with. A command is for a running, foreground host: a cold launch with a URL isn't handled.
    func scene(_ scene: UIScene, openURLContexts urlContexts: Set<UIOpenURLContext>) {
        for context in urlContexts {
            guard let sdk else {
                show(.failed("A command arrived before the run started."))
                continue
            }
            sdk.perform(commandURL: context.url)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        Task { @MainActor in
            record("authorization \(Self.name(of: locationManager.authorizationStatus))")
            advance()
        }
    }

    private static func parseRun(scenarioName: String, permissionName: String?, formJSON: String?, trackingFormJSON: String?) throws -> RequestedRun {
        guard let scenario = RadarE2EScenario(rawValue: scenarioName) else {
            throw RadarE2EFailure("Unknown scenario \(scenarioName).")
        }
        let permissionName = permissionName ?? RadarE2EPermissionRequest.noRequest.rawValue
        guard let permission = RadarE2EPermissionRequest(rawValue: permissionName) else {
            throw RadarE2EFailure("Unknown permission request \(permissionName).")
        }
        return RequestedRun(
            scenario: scenario, permission: permission,
            form: try decodeForm(formJSON, variable: RadarE2EEnvironment.trackOnceForm, name: "trackOnce form", default: .plain),
            trackingForm: try decodeForm(
                trackingFormJSON, variable: RadarE2EEnvironment.trackingForm, name: "tracking form",
                default: RadarE2ETrackingForm(preset: .continuous, script: .keepTracking, intervals: .custom)))
    }

    /// Decodes the JSON in an environment variable, or returns `fallback` when it is absent. The error never echoes the input.
    private static func decodeForm<Form: Decodable>(_ json: String?, variable: String, name: String, default fallback: Form) throws -> Form {
        guard let json else { return fallback }
        guard let form = try? JSONDecoder().decode(Form.self, from: Data(json.utf8)) else {
            throw RadarE2EFailure("\(variable) is not a valid \(name) (expected JSON from \(Form.self)).")
        }
        return form
    }

    private func addResultLabel(to controller: UIViewController) -> UILabel {
        let label = UILabel()
        label.text = "Running"
        label.accessibilityIdentifier = "radar-e2e-result"
        label.textAlignment = .center
        label.numberOfLines = 0
        label.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: controller.view.layoutMarginsGuide.leadingAnchor),
            label.trailingAnchor.constraint(equalTo: controller.view.layoutMarginsGuide.trailingAnchor),
            label.centerYAnchor.constraint(equalTo: controller.view.centerYAnchor),
        ])
        return label
    }

    /// Asks for the next permission the run needs once the scene is active, or starts the run once the permission state is settled.
    private func advance() {
        guard let requestedRun, !runStarted else { return }
        switch (requestedRun.permission, locationManager.authorizationStatus) {
        case (.noRequest, _):
            start(requestedRun)
        case (_, .notDetermined):
            guard isSceneActive else { return }
            requestWhenInUse()
            reaskWhileNotDetermined()
        case (.always, .authorizedWhenInUse) where !requestedAlways:
            guard isSceneActive else { return }
            requestedAlways = true
            locationManager.requestAlwaysAuthorization()
            record("requested always")
            startIfStillWaiting(afterSeconds: Self.alwaysPromptTimeoutSeconds)
        case (.always, .authorizedWhenInUse):
            // Wait for the Always prompt's answer: an authorization change, the prompt closing, or the timeout.
            return
        default:
            start(requestedRun)
        }
    }

    private func requestWhenInUse(again: Bool = false) {
        locationManager.requestWhenInUseAuthorization()
        record(again ? "requested whenInUse again" : "requested whenInUse")
    }

    /// Asks again every few seconds while the status stays `.notDetermined`, in case iOS dropped a request. It ends when the status changes or the run starts.
    private func reaskWhileNotDetermined() {
        guard reaskTask == nil else { return }
        reaskTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(RadarE2EPermissionFlow.reaskIntervalSeconds) * NSEC_PER_SEC)
                guard let self, !Task.isCancelled else { return }
                switch RadarE2EPermissionFlow.reask(
                    status: self.locationManager.authorizationStatus, sceneActive: self.isSceneActive, runStarted: self.runStarted)
                {
                case .ask: self.requestWhenInUse(again: true)
                case .wait: continue
                case .stop: return
                }
            }
        }
    }

    /// iOS drops an authorization request made while the scene isn't active. `sceneDidBecomeActive` calls `advance()` again, so a deferred request is made then.
    private var isSceneActive: Bool {
        window?.windowScene?.activationState == .foregroundActive
    }

    /// Starts the run after a delay unless an authorization change starts it first.
    private func startIfStillWaiting(afterSeconds seconds: Int) {
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds) * NSEC_PER_SEC)
            guard let self, let requestedRun = self.requestedRun, !self.runStarted else { return }
            self.start(requestedRun)
        }
    }

    private func start(_ run: RequestedRun) {
        runStarted = true
        reaskTask?.cancel()
        Task { @MainActor in
            do {
                let sdk = try await RadarE2ESDK(configuration: RadarE2EConfiguration(), resume: run.scenario == .resumeTracking)
                self.sdk = sdk
                defer { sdk.reset() }
                show(await sdk.run(run.scenario, form: run.form, trackingForm: run.trackingForm) { show($0, finished: false) })
            } catch {
                show(.failed(error.localizedDescription))
            }
        }
    }

    /// Publishes `result` as the label's accessibility value. A finished run also changes the label text to `Done`. A tracking run publishes again and again, and the text stays `Running`.
    private func show(_ result: RadarE2EResult, finished: Bool = true) {
        var result = result
        result.locationAuthorization = Self.name(of: locationManager.authorizationStatus)
        result.permissionSteps = permissionFlow.steps
        resultLabel?.text = finished ? "Done" : "Running"
        resultLabel?.accessibilityValue = (try? JSONEncoder().encode(result)).flatMap { String(data: $0, encoding: .utf8) }
    }

    /// Adds a step to the permission flow. Until the run starts it also publishes the steps, so a UI test that gives up waiting for a prompt can report what the host did.
    private func record(_ event: String) {
        permissionFlow.record(event, atSeconds: ProcessInfo.processInfo.systemUptime - launchedAt)
        if !runStarted { show(.waiting, finished: false) }
    }

    private static func name(of state: UIScene.ActivationState) -> String {
        switch state {
        case .unattached: "unattached"
        case .foregroundActive: "foregroundActive"
        case .foregroundInactive: "foregroundInactive"
        case .background: "background"
        @unknown default: "unknown"
        }
    }

    private static func name(of status: CLAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: "notDetermined"
        case .restricted: "restricted"
        case .denied: "denied"
        case .authorizedAlways: "authorizedAlways"
        case .authorizedWhenInUse: "authorizedWhenInUse"
        @unknown default: "unknown"
        }
    }
}
