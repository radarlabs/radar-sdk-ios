# iOS SDK end-to-end tests

These tests run the Radar SDK on an iOS simulator against the live Radar API and a Radar test project. They stub nothing. They run separately from the SDK's unit tests.

## Layout

| Folder | Contents |
|---|---|
| `Helpers/` | Code the host app uses: configuration, the SDK driver (`RadarE2ESDK`), and the SDK log parser (`RadarE2ETrackLog.swift`). The parser is also compiled into `RadarSDKTests`, whose `RadarE2ETrackLogTests` run with the unit tests (`make test`, and CI). |
| `Scenarios/` | The scenarios and `trackOnce` forms the host app can run, and the result it reports. The XCUITests share this code. |
| `TestHost/` | The `RadarE2ETestHost` app. XCUITests launch it. |
| `XCUITestWrapper/` | XCUITests that launch the host app and answer system permission prompts. |

One suite, `RadarSDKE2EPermissionUITests`, launches the host app, resets its location permission for each test, taps the system prompts, and checks what the host reports. Put every test that varies permissions or `trackOnce` options here.

## What the tests check

Every request is checked in three places, and all three must agree:

- the SDK callback
- the request the SDK logged
- the server response the SDK logged

The driver forces the SDK log level to debug for each run, whatever the project's SDK configuration says. It also turns off the SDK's console output, because at debug level the SDK prints request headers, and those include the key. A failure message names the field that didn't match and its value. It never includes log lines, headers, or the key.

For a successful `trackOnce`:

- The callback status is `SUCCESS`. The user has this run's user ID, is marked foreground, has the source the form reports, and is within 100 m of the fixture location.
- The logged `/v1/track` request has the same user ID, foreground flag, source, and location. It is the only track request, and replays count as track requests.
- The logged response has status 200 and the same user ID, foreground flag, source, and location. If the response has a `meta.code`, it is 200.

The source depends on the `trackOnce` form:

| Form | Source |
|---|---|
| `trackOnce()` | `FOREGROUND_LOCATION` |
| `trackOnce(desiredAccuracy:beacons:)` | `FOREGROUND_LOCATION` |
| `trackOnce(location:)` | `MANUAL_LOCATION`. It posts the fixture location and needs no location permission. |

The SDK doesn't send the desired accuracy to the server, so the accuracy tests show that the form reaches the server and succeeds, not that the SDK honoured the accuracy.

## Setup

You need:

- A dedicated simulator. Set `SIMULATOR_UDID` to its UDID. `xcrun simctl list devices` prints it.
- A Radar test project. In its SDK configuration, turn off `syncAfterSetUser`, `trackOnceOnAppOpen`, and `startTrackingOnInitialize`, and set replay to none in its tracking options. Otherwise the SDK can send extra or replayed track requests, and the run fails.
- The two environment variables below, set in the shell that runs `xcodebuild`.

| Variable | Value |
|---|---|
| `TEST_RUNNER_RADAR_E2E_BASE_URL` | The Radar API origin for the key's environment. The dashboard and marketing site won't work. Use HTTPS, or HTTP on `localhost` or `127.0.0.1`, with no path or query. |
| `TEST_RUNNER_RADAR_E2E_PUBLISHABLE_KEY` | The project's test publishable key. It starts with `prj_test_pk_`. |

`xcodebuild` strips the `TEST_RUNNER_` prefix, so the tests read `RADAR_E2E_BASE_URL` and `RADAR_E2E_PUBLISHABLE_KEY`. Pass the key only through the environment, never in a file in the repo. The SDK caches the key in the host app's UserDefaults on the simulator. Each test clears the SDK's stored settings before it starts.

## Run RadarSDKE2EPermissionUITests

This scheme needs no manual permission step. The tests find the prompt buttons by their iOS 26.2 labels, such as "Allow While Using App" and "Change to Always Allow". Other iOS versions may use different labels.

```sh
xcrun simctl bootstatus "$SIMULATOR_UDID" -b
xcrun simctl location "$SIMULATOR_UDID" set 40.78382,-73.97536

xcodebuild -project RadarSDK.xcodeproj -scheme RadarSDKE2EPermissionUITests \
  -destination "id=$SIMULATOR_UDID" -derivedDataPath .build/e2e \
  -parallel-testing-enabled NO test
```

## Run in CI

`.github/workflows/e2e.yml` runs this scheme against staging on BrowserStack real devices, one each on iOS 15, 16, 17, 26 and 27:

- on a PR with the `run-e2e` label, when the label is added and on each push after that
- on each push to `master`, after the merge queue merges

The check is optional and never blocks merging. PRs from forks don't run it, because they don't get repository secrets.

To run it by hand, open the workflow in the Actions tab and choose **Run workflow**:

| Input | Effect |
|---|---|
| `target` | `staging` (default) or `production`. |
| `server_pr` | Optional. A `radarlabs/server` PR number. The tests run against that PR's preview API, `https://api-server-pr-<n>.use1.radar-staging.com`, with the staging key. Wait for the PR's preview deployment to finish first. Staging only. |
| `runner` | `browserstack` (default) or `simulator`, which runs on an iOS 26.2 simulator on the CI runner. |

### BrowserStack

The workflow builds the host app and test runner for devices, signed for development in team `96GHH65B9D`. `.github/scripts/run-browserstack-e2e.sh` uploads both, starts one BrowserStack build on every device with the fixture location spoofed, and waits for it. The job summary lists each device's result and links to the BrowserStack build. The job fails unless every device passes.

It reads these repository secrets:

| Secret | Value |
|---|---|
| `BROWSERSTACK_USERNAME`, `BROWSERSTACK_ACCESS_KEY` | BrowserStack App Automate credentials. |
| `APP_STORE_CONNECT_API_KEY` | The contents of an App Store Connect team API key's `.p8` file. The key needs the Admin role, so Xcode can create a cloud-managed development certificate and profiles. |
| `APP_STORE_CONNECT_API_KEY_ID`, `APP_STORE_CONNECT_API_ISSUER_ID` | That key's ID and issuer ID. |

To run it from your Mac, build for devices, then run the script with the four environment variables it lists at the top:

```sh
xcodebuild -project RadarSDK.xcodeproj -scheme RadarSDKE2EPermissionUITests \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath .build/e2e \
  -allowProvisioningUpdates DEVELOPMENT_TEAM=96GHH65B9D build-for-testing

.github/scripts/run-browserstack-e2e.sh .build/e2e/Build/Products/Debug-iphoneos
```

The workflow builds the API URL itself and never takes a key or URL as an input, because inputs are public in this repository. Each target reads its key from a secret:

| Target | GitHub environment | Secret |
|---|---|---|
| `staging` | `staging` | `RADAR_E2E_STAGING_PUBLISHABLE_TEST_KEY` |
| `production` | `production` | `RADAR_E2E_PRODUCTION_PUBLISHABLE_TEST_KEY` |

Set the production secret on the `production` environment only. Restrict that environment to the `master` branch and require a reviewer, so no other branch can read the key. The production test project needs the same SDK configuration as the staging one (see Setup).

## Add a test

A new `trackOnce` permutation is one test in `RadarTrackOncePermissionUITests`: call `run(.trackOnce, request:answers:form:)`, then `assertForegroundSuccess`. Pass `source:` when the form reports a source other than `FOREGROUND_LOCATION`, as `trackOnce(location:)` does. `testTrackOnceWithLowAccuracy` shows the pattern.

The UI test passes the form to the host as JSON in `RADAR_E2E_TRACK_ONCE_FORM`. When the variable is absent, the host runs `trackOnce()`.

To test a new `trackOnce` form, add a case to `RadarE2ETrackOnceForm` and handle it in `RadarE2ESDK.trackOnce(form:)`. If the form reports a different source, add it to `RadarE2ESDK.expectedSource(for:)`.

To add a permission journey, follow these steps:

1. Add a case to `RadarE2EScenario`.
2. Handle that case in `RadarE2ESDK.run(_:form:)`.
3. Call `run(_:request:answers:)` from a subclass of `RadarE2EPermissionUITestCase`.
