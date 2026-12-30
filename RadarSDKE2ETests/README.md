# iOS SDK end-to-end tests

These tests run the Radar SDK on an iOS simulator against the live Radar API and a Radar test project. They stub nothing. They run separately from the SDK's unit tests.

## Layout

| Folder | Contents |
|---|---|
| `Helpers/` | Code the host app uses: configuration, the SDK driver (`RadarE2ESDK`, whose `startTrip` call sits in `RadarE2ESDK+Trips.swift`), the SDK log parser (`RadarE2ETrackLog.swift`), and the permission steps and re-ask rule (`RadarE2EPermissionFlow.swift`). The parser, the permission flow, the configuration and the scenario types are also compiled into `RadarSDKTests`, whose `RadarE2ETrackLogTests`, `RadarE2EPermissionFlowTests`, `RadarE2EServerTests`, `RadarE2EServerUserTests`, `RadarE2EServerTripTests` and `RadarE2EScenarioTests` run with the unit tests (`make test`, and CI). |
| `Scenarios/` | The scenarios and `trackOnce` forms the host app can run, and the result it reports. The XCUITests share this code. |
| `TestHost/` | The `RadarE2ETestHost` app. XCUITests launch it. Its `Info.plist` registers the `radare2e` URL scheme that commands use and the `location` background mode, and Xcode merges it into the generated one. |
| `XCUITestWrapper/` | XCUITests that launch the host app and answer system permission prompts: `RadarTrackOncePermissionUITests`, `RadarTrackingPermissionUITests` and `RadarMovementUITests`, whose nearby-sync and preset-switch journeys sit in `RadarMovementUITests+PresetsAndSync.swift`, whose background and killed-app journeys sit in `RadarMovementUITests+AppStates.swift`, and whose trip journeys sit in `RadarMovementUITests+Trips.swift`. `RadarE2EServer.swift` is not a test: it reads the staging test project with its secret key, and is also compiled into `RadarSDKTests`. The host app never gets it. |

One suite, `RadarSDKE2EPermissionUITests`, launches the host app, resets its location permission for each test, taps the system prompts, and checks what the host reports. When a test ends, it resets the permission again before it terminates the host, so a region the run left can't relaunch the host in the background, where the next test's launch would attach to it. Put every test that varies permissions or `trackOnce` options in `RadarTrackOncePermissionUITests`. Put every `startTracking` and `stopTracking` journey in `RadarTrackingPermissionUITests`. Put every journey that moves the device along a route in `RadarMovementUITests`; it runs only on the simulator lane against staging.

## What the tests check

Every request is checked in three places, and all three must agree:

- the SDK callback
- the request the SDK logged
- the server response the SDK logged

The driver forces the SDK log level to debug for each run, whatever the project's SDK configuration says. It also turns off the SDK's console output, because at debug level the SDK prints request headers, and those include the key. A failure message names the field that didn't match and its value. It never includes log lines, headers, or the key.

A wait that times out adds what the screen and the host showed at that moment: the alerts springboard listed, with their buttons, and the host's last published result (`status`, `failures`, `locationAuthorization`, `isTracking`, `elapsed`, `useSwiftLocationManager`, `commands`, each track's source, status, distance from the fixture and whether its response had the trip, `locationEvents`, and `permissionSteps`). It names no user ID, key or API URL. Read it to tell a missing prompt from a host that never got a location fix. When the prompt never came, `permissionSteps` shows whether the host asked for it.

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

## Tracking scenario

The `startTracking` scenario calls `Radar.startTracking(trackingOptions:)`, unless the script is `waitForTrip`, and never finishes. The host republishes its result about once a second, and the result label stays `Running`. A `trackOnce` run publishes a `WAITING` result while it waits for a permission answer, then once more when it finishes, and changes the label to `Done`. `trackOnceResult(of:)` skips the `WAITING` result. The host runs until the UI test terminates or relaunches it. The UI test calls `launch`, then `result(of:within:where:)`, which polls the published result until a condition holds or its deadline passes. It throws if the host publishes a `failure` first.

The UI test passes the form to the host as JSON in `RADAR_E2E_TRACKING_FORM`. When the variable is absent, the host tracks with `continuous`, `keepTracking` and `custom` intervals. It also generates the user ID and passes it in `RADAR_E2E_USER_ID`, which the host always uses.

| Field | Values |
|---|---|
| `preset` | `continuous` is `presetContinuous`. `responsive` is `presetResponsive`. |
| `script` | `keepTracking` tracks until the app ends. `stopAfterFirstTrack` calls `stopTracking` once, when a track has a response and the app monitors a region of the SDK's, and keeps publishing. `waitForTrip` never calls `startTracking`: a `startTrip` command starts it. |
| `intervals` | `custom` sets the preset's moving interval, and its stopped interval when nonzero, to 10 s and its sync interval to 5 s (`responsive` keeps its stopped interval of 0, no updates while stopped), and its stop duration to 20 s (`stopDistance` stays 70 m), so a test waits seconds for a timer tick or a stop, not minutes. `preset` runs the SDK preset unchanged, with its 140 s stop duration. |

Each published result carries:

| Field | Value |
|---|---|
| `isTracking` | `Radar.isTracking()`. |
| `tracks` | One `Track` for each track request the SDK logged since launch: whether the user ID matches, `foreground`, `source`, `latitude`, `longitude`, `accuracy`, `updatedAtMsDiff` (the location's age in milliseconds) and `requestStopped` (`stopped`: what the SDK sent) from the request, and, from the response, `statusCode`, `events` (each event's type and, for a geofence or trip event, that geofence's or trip's `externalId`), `stopped` (`user.stopped`), `userUpdatedAtMs` (`user.updatedAt`, in milliseconds since 1970), `geofences` (the `externalId` of each of `user.geofences`) and `tripExternalId` (the `externalId` of `user.trip`). All six are nil until the response is logged, and the last five stay nil when it doesn't carry them. A nil `tripExternalId` while a trip is active means the SDK drops its trip. |
| `timerStartCount` | How many times the SDK scheduled its update timer since the run started, from its debug log. |
| `regions` | One `Region` for each region the app monitors: its `identifier`, and its center and radius, which are nil for a beacon region. |
| `status` | The first `didFail(status:)` the delegate got, otherwise `SUCCESS`. |
| `failure` | A broken precondition: remote tracking options, which replace the preset, a fresh launch that couldn't start cleanly (the SDK config never arrived, or regions from an earlier run were still monitored), or a command the host couldn't run or that ended in an error. |
| `elapsed` | Seconds since `startTracking` was called, since the config arrived with `waitForTrip`, or since the scenario started on `resumeTracking`, on a monotonic clock. |
| `regionsAtStop` | The regions the app monitored when `stopAfterFirstTrack` called `stopTracking`. Nil until then. |
| `failures` | Every `didFail(status:)` the delegate got, in order. Tracking tests fail on any of them except `ERROR_LOCATION`, which sends no track: a real device can fail one location request right after a test moves its spoofed location. |
| `useSwiftLocationManager` | The SDK config's `useSwiftLocationManagerV2` flag, which tells which location manager the run exercised. Set for `trackOnce` too, when its callback arrives or it gives up waiting for one. The movement journeys require it to be true. |
| `commands` | One `CommandAck` for each command that finished, in order: the command, `trackRequestCount`, the number of track requests the SDK had logged when it ran (tracks at that index and later came after the command), and `elapsed`, the host's `elapsed` when it ran. A trip command's ack comes only when the SDK calls back, so tracks past its count can still predate the trip's change. A test times a window from the ack's `elapsed`, not from the snapshot that first showed it. Empty until the first command. |
| `permissionSteps` | The host's permission steps so far, each led by the seconds since launch: `sceneConnected`, `sceneActive <state>`, `authorization <status>` when the authorization changes, `requested whenInUse`, `requested whenInUse again` and `requested always`. Set on every result, including the `WAITING` one. While the status stays `notDetermined` in an active scene, the host asks again every 3 s, because a request made while the prompt shows does nothing. Tests don't assert on it. |
| `locationEvents` | How the SDK's location requests ended, from its debug log, in order: `handled <SOURCE>`, `timeout`, or `error <domain> <code>`, where `other` stands for a source or domain that isn't a plain identifier. A `trackOnce` run reports those since the call began, a tracking run the last 10. Tests don't assert on it. |

What the tracking tests rely on:

- Tracking sends `BACKGROUND_LOCATION` with `foreground: true` while the host is open.
- `startTracking` sends no track at once. Under While Using with `continuous`, the first track comes on the first timer tick of the interval in use, and the next one a tick later. That interval is 10 s with `custom` and 30 s with `preset`. A failed location fix costs a whole tick, so the tests allow extra ticks for it.
- `resumeTracking` is the scenario `relaunch(_:)` starts after it terminates the host. It keeps the settings and regions the earlier run left, fails unless the persisted user ID is `RADAR_E2E_USER_ID`, and never calls `startTracking`. The SDK starts tracking again from its stored settings. `relaunch(_:)` doesn't reset the permission or set the device location.
- Every other launch that names a scenario wipes the host's stored settings and stops monitoring every region the app still has, then waits until none is listed. Regions outlive the process, so without this a tracking test's regions would reach the next test's region checks.
- A fresh tracking launch calls `startTracking` only once the SDK has stored its config, because the config selects the location manager `startTracking` uses.

**Commands.** A test can drive a running host by opening a URL in it. Once the command finishes, the host adds a `CommandAck` to `commands` and publishes it.

| URL | What the host calls |
|---|---|
| `radare2e://setPreset?preset=continuous` or `preset=responsive` | `startTracking` with that preset at the launch form's intervals and script |
| `radare2e://startTrip?destinations=["entry-exit"]` (percent-encoded) | `startTrip` to the movement geofences with those external IDs. Two or more make a trip with a leg for each, in order. If the host isn't tracking, it passes the launch form's tracking options |
| `radare2e://completeTripLeg` | `updateCurrentTripLeg` with `completed` |
| `radare2e://completeTrip` | `completeTrip` |
| `radare2e://cancelTrip` | `cancelTrip` |

A trip command finishes when the SDK calls back. Any status but `SUCCESS` becomes a `failure`. Each run has one trip, whose external ID is `trip-` and the run's user ID.

`send(_:to:after:)` opens the URL with `XCUIDevice.shared.system.open` and waits for the ack within 20 s, so a test never sleeps. It doesn't use `XCUIApplication.open`, which terminates the host and launches it again with the URL. It needs iOS 16.4 or later and skips below it. Commands are for a foreground run of `startTracking` that has started, which with the `waitForTrip` script doesn't track until `startTrip`: a URL the host can't parse, or one that arrives first, becomes a `failure` and fails the wait at once. A `failure` published with the ack, such as remote tracking options rejecting the switch, fails `send` too. The host never echoes the URL.

## Setup

You need:

- A dedicated simulator. Set `SIMULATOR_UDID` to its UDID. `xcrun simctl list devices` prints it.
- A Radar test project. In its SDK configuration, turn off `syncAfterSetUser`, `trackOnceOnAppOpen`, and `startTrackingOnInitialize`, and set replay to none in its tracking options. Otherwise the SDK can send extra or replayed track requests, and the run fails.
- For the tracking tests, the project must return no remote tracking options in `meta`, and `startUpdatesWhileInUse` must be off in its SDK configuration. Remote options replace the preset, and the host reports that in `failure`. `startUpdatesWhileInUse` makes the responsive preset start timed updates under While Using, which the `testStartTrackingResponsiveWhileInUseStartsNoUpdates` test forbids.
- The environment variables below, set in the shell that runs `xcodebuild`.

| Variable | Value |
|---|---|
| `TEST_RUNNER_RADAR_E2E_BASE_URL` | The Radar API origin for the key's environment. The dashboard and marketing site won't work. Use HTTPS, or HTTP on `localhost` or `127.0.0.1`, with no path or query. |
| `TEST_RUNNER_RADAR_E2E_PUBLISHABLE_KEY` | The project's test publishable key. It starts with `prj_test_pk_`. |
| `TEST_RUNNER_RADAR_E2E_SECRET_KEY` | Only for `RadarMovementUITests`, which runs against a staging base URL (a host that ends `.radar-staging.com`). The staging test project's secret key. It starts with `prj_test_sk_`. Only the UI test process reads it: the host app never gets it. On any other base URL the movement tests skip. |
| `TEST_RUNNER_RADAR_E2E_TRACKING_OPTIONS` | Optional. `preset` runs the tracking tests with the SDK presets unchanged, which takes much longer. Unset runs the `custom` intervals. |

`xcodebuild` strips the `TEST_RUNNER_` prefix, so the tests read `RADAR_E2E_BASE_URL`, `RADAR_E2E_PUBLISHABLE_KEY`, `RADAR_E2E_SECRET_KEY` and `RADAR_E2E_TRACKING_OPTIONS`. Pass the key only through the environment, never in a file in the repo. The SDK caches the key in the host app's UserDefaults on the simulator. Each test clears the SDK's stored settings before it starts.

## Movement tests

`RadarMovementUITests` moves the device along a route with `XCUIDevice.shared.location` while the host tracks, and checks the geofence events the server answers. It runs only on the simulator and only against staging: its fixtures exist only on the staging test project, and it reads them with the secret key. Anywhere else it skips. On staging, a base URL that isn't HTTPS, or a missing or malformed `RADAR_E2E_SECRET_KEY`, fails it: the key goes in a request header, so it never goes out in cleartext.

When a journey ends, `launchJourney` puts the device back at the fixture. If the journey moved it, that happens no sooner than 35 s after the last move. locationd ignores a significant-location change within about 30 s of its last one, and responsive tracking starts from that last one. A return any sooner leaves it at a far stop, and a later responsive test then tracks from there, such as `testStartTrackingResponsiveWithAlwaysSetsBubbleGeofence` setting its bubble there. `testStartTrackingContinuousSendsTracks` moves the device only 250 m, well inside the 500 m a significant change needs, so its move never becomes that last one. This adds up to about 35 s to each journey.

`testForegroundRouteEntersAndExitsEachGeofenceOnce` tracks with `continuous`, `.whenInUse` and the usual `custom` or `preset` intervals. Before it moves the device, it runs the fixture precheck below. Then it waits for the first track and checks that the Swift location manager runs.

The geofences are more than 1.2 km from the fixture, so the test doesn't walk to them. For each edge it jumps the device to 50 m before the edge, then walks it across to 50 m past the edge, at 20 m/s in steps of at most 50 m. Every crossing heads south, on the fixture's longitude:

1. `entry-exit` in, across its north edge. The test waits for `user.entered_geofence` for `entry-exit`.
2. `entry-exit` out, across its south edge. It waits for `user.exited_geofence`.
3. `overlap-a` in, across its north edge. It waits for the entry and a later track that lists `overlap-a` in `user.geofences`. Then `overlap-b` in, across its north edge. It waits for the entry into each, and a later track that lists both.
4. `overlap-a` out, across its south edge. It waits for the exit and a later track. Then `overlap-b` out, across its south edge. It waits for the exit from each, and a later track within 100 m of the last point, so the checks below and the server read see a track from the end of the route.

Each jump lands in the same geofences the previous crossing ended in, so a jump never enters or leaves a geofence: every entry and every exit comes from a walked crossing. `RadarE2EServerTests` checks this for the fixture layout. The device parks at the end of each crossing, so the speed only keeps the steps in order, and a whole run takes a little over two minutes with the `custom` intervals.

A step comes when the host's `elapsed` has advanced by the step's length over the speed, so a host that stops publishing fails the walk. Each wait ends at a deadline, never a sleep, and waits for one more responded track after the events, so a duplicate entry or exit shows before the route moves on. A failed wait lists the geofence events seen so far and what the host showed.

At the end, each of the three geofences has exactly one entry and one exit across all responded tracks, the entry first. Every track has status 200 and this run's user ID, every track that carried a movement geofence's event was sent in the foreground, and no failure but `ERROR_LOCATION` was reported. Then the test reads the user from the server for up to 25 s, because the server can lag or stall on a read, until it is within 100 m of the last point and in none of the movement geofences. It doesn't read `stopped`: the device parks for 10 to 20 s at each hold, so whether the SDK has stopped by the end is a race.

The events come only from the `/v1/track` responses the SDK logged, never from `GET /v1/events`. The test process reads the server only for the fixtures and the final user.

`testForegroundStopInsideDwellStopGeofenceStopsAndDwellsOnce` starts like the route journey: the `dwell-stop` fixture precheck, the first track, and the Swift location manager check. Its route runs on the fixture's longitude. The device jumps to 150 m north of `dwell-stop`'s centre, 50 m outside, and walks to stop A, 60 m north of the centre and 40 m inside, where it holds still. The test waits, in order:

1. For `user.entered_geofence` for `dwell-stop`, and a later track that lists it in `user.geofences`. A foreground track enters a geofence with stop detection on at once, so the entry doesn't wait for a stop.
2. For `user.dwelled_in_geofence` for `dwell-stop`, and a later track that lists it.
3. For a track within 25 m of A whose request `stopped` and response `user.stopped` are both true. The server copies the flag from the request, so the two agree only when the SDK sent it and the server stored it as sent. A track whose request params weren't logged never matches.

Then the device jumps 120 m to stop B, 60 m south of the centre and still inside, in one step, so no fix lands partway and restarts the SDK's stop clock short of B. The test waits for a track within 25 m of B with `stopped` false in both request and response, since the SDK reports moving after a 120 m jump. It then waits for a later track within 25 m of B with `stopped` true, and for one more after that, so a duplicate event on the next response shows before the counts. Each stop wait allows `stopDuration`, two ticks and a margin, which is 55 s with the `custom` intervals. A and B are 120 m apart, so a track at one never counts for the other.

At the end, across all responded tracks up to that last one, `dwell-stop` has exactly one entry and one dwell, the entry on an earlier track, and no exit. The dwell must come on the first track after the geofence's dwell threshold, 0.25 min or 15 s, on the server's own clock: each track's `userUpdatedAtMs`, the `user.updatedAt` the server answers with and measures dwell from. The first track whose `userUpdatedAtMs` is more than 15 s after the entry track's must be the one that carries the dwell, with no tolerance, so no earlier track may be past the threshold. The tracks pass the route journey's checks. Then the test reads the user from the server, as above, until it is within 100 m of B, stopped, in `dwell-stop`, and its `updatedAt` is no earlier than the `userUpdatedAtMs` of the first stopped track at B, so a replica that hasn't stored that track can't pass. The journey takes about two minutes with the `custom` intervals.

`testNearbySyncMonitorsTheMovementGeofencesWithinOneKilometre` starts like the others, with the precheck of all four geofences, but asks for Always (it answers Allow While Using, then Change to Always Allow), because region monitoring needs it. After the first track and the Swift location manager check, it jumps the device to three stops in turn: the fixture, where launch left it; the centre of `entry-exit`; and 75 m south of the centre of `overlap-a`. At each stop it waits for one snapshot that has a new responded track within 25 m of the stop and in which the movement geofences the host monitors are exactly the ones the server's 1,000 m nearby sync returns there: none at the fixture, `entry-exit`, `overlap-a` and `overlap-b` at the second stop, and all four at the third. The SDK registers a synced geofence as a `radar_geofence_<_id>` region at the server's centre, so the test matches a region to a fixture by its centre, within 1 m, not by name. A matched region whose radius isn't the fixture's, within 1 m, fails the journey. The set must match exactly, so a geofence that syncs too early or never fails the wait. A failed wait names the stop, the movement geofences monitored, how many `radar_geofence_` regions the host monitors (the SDK keeps at most 19, so clutter shows), and what the host showed. At the end the tracks pass the usual checks, and the test reads the user from the server, as above, until it is within 100 m of the last stop and in `overlap-a` and `overlap-b`. The previous stop is 826 m from it, so a replica that still shows the earlier track fails the location check and is read again. The journey takes about a minute with the `custom` intervals.

`testSwitchingPresetsWhileTrackingAppliesAtOnce` sits in `RadarMovementUITests` because it ends with a server read, which needs the secret key. It tracks with `continuous` under While Using, jumps the device 200 m north, away from the geofences and past `stopDistance`, and waits for a track at the new spot that reports moving. Then it sends `setPreset` `responsive` through the command channel and waits for the ack, which proves the channel end to end, and checks `isTracking`. It skips there while FENCE-3337 is open: switching to `responsive` while moving under While Using leaves the continuous timer running, so the checks below fail. Delete the `XCTSkipIf` line when it is fixed.

Below the skip, the device keeps moving through the switch: every half tick of the host's clock it jumps 90 m further north, so no fix is within `stopDistance` (70 m) of an earlier one. A device that parks, or comes back to a spot it took a fix at, stops after `stopDuration`, and then a timer that should have stopped goes quiet on its own, which would let the first check pass with the bug. It stops jumping once the timer has restarted. The journey checks:

1. In the 3 ticks and 5 s after the ack, at most one timer track (`BACKGROUND_LOCATION`) comes (the quiet window). A timer still running would send at least two, even after one failed fix. Region tracks don't count: the jumps can cross a region the SDK monitors. The window starts at the ack's `elapsed`.
2. After the switch back to `continuous`, no timer track follows within half a tick, because `startTracking` sends none at once.
3. Two answered timer tracks that report moving follow the switch back, so the timer restarted. No two timer requests since the switch back, answered or not, have fixes less than half a tick apart, and each has an answer, so a second timer or a fix sent twice fails.
4. The tracks pass the usual checks. The server user must be within 100 m of the last spot, in no movement geofence, and updated no earlier than the last of those tracks, so a replica that hasn't stored a track from after the switches can't pass.

`testBackgroundMoveSendsTracksAndEntersGeofenceOnce` tracks with `continuous` under Always. It presses Home, waits until the host runs in the background, and jumps the device to the centre of `entry-exit`. A background host's label can't be read, so the test waits on the server until the user is there and in `entry-exit`. Then it brings the host back and reads what it published: a track with `foreground: false` at the centre, exactly one entry, sent in the background, and one more track after it, so a duplicate entry shows.

`testMoveAfterSystemKillRelaunchesHostAndSendsTrack` tracks with `responsive` under Always, waits until the same bubble geofence has stayed for 25 s, and ends the host with `app.terminate()`. The SDK replaces the bubble on every fix, so by then it has also sent no track for 25 s, longer than the sync interval inside which it would drop the exit. Then the test jumps the device 400 m north: out of the 100 m bubble, and short of the 500 m significant change that could relaunch the host too. iOS relaunches the host in the background for the region exit. The test waits for that state, then for the server to show a user at the new spot, updated after the last track before the kill, whose source is `GEOFENCE_EXIT`. The relaunched SDK's timer sends tracks too, so accepting its `BACKGROUND_LOCATION` would pass a dropped exit. The server keeps only the last track's source, so this journey always uses the preset's own intervals, `custom` run or not: their 150 s timer can't replace the exit's source before the test reads it.

- `app.terminate()` is a system kill, as when iOS reclaims memory. It isn't the user's swipe-up force quit, after which iOS doesn't relaunch the app. Check that one by hand.
- A relaunched host has no scenario in its environment and no scene connects, so it publishes nothing. It initializes the SDK with the key and host the last run stored, and the SDK resumes tracking by itself. With no stored key, it does nothing.
- Only `responsive` is relaunched at the fixture: `continuous` sets no bubble geofence, and no movement geofence is close enough to sync, so it monitors no region there unless the project has another geofence nearby. Near synced geofences it does monitor regions.

`testTripArrivesAtItsDestinationOnceAndCompletes` and `testTripWithSeveralDestinationsCompletesThemInOrder` track with `continuous` under While Using and start a trip: the first to `entry-exit`, the second to `entry-exit` and then `overlap-a`. For each destination the device jumps to just outside its edge and walks in. The test waits for `user.arrived_at_trip_destination` in a logged `/v1/track` response and one more track, so a duplicate shows. Then it sends `completeTrip`, or `completeTripLeg` for each leg, where completing the last leg completes the trip.

- Each destination has exactly one arrival event, on a track inside it. Two timer tracks follow the end of the trip, so tracking is still on: one may already have been on its way.
- The server must show the user in the last destination and the trip as `completed`. With several destinations, each leg must also have arrived and completed before the next one arrived.
- `user.approaching_trip_destination` isn't checked: it depends on the routing ETA.
- The second journey needs multiple-destination trips enabled on the staging test project. Without them the server ignores the legs, and the journey fails at the start with `Staging fixtures missing:`.
- Both need the project setting `useDwellsForTripEvents` off, because the destinations have no dwell threshold, and **Arrived at trip destination** selected if the project has saved its trip event types. Otherwise no arrival comes, and the wait times out without naming the setting.

`testCancelingATripStartedWithTrackingOffTurnsTrackingOff` launches the host with the `waitForTrip` script, so nothing tracks. Starting a trip turns tracking on and sends a timer track. Canceling it must turn tracking off: `isTracking` is false at the ack and after more than three ticks, with at most one timer track in between, which may have been on its way. The server must show the trip as `canceled`.

## Movement fixtures

The movement tests expect four geofences on the staging test project. Make them by hand in test mode and enable them: there is no script. Each is a circle with tag `e2e-movement` and longitude `-73.97536`, the fixture's. `RadarE2EConfiguration.swift` holds the same values.

| externalId | Latitude | Radius (m) | `dwellThreshold` (minutes) | `stopDetection` | South of the fixture |
|---|---|---|---|---|---|
| `entry-exit` | 40.77211 | 100 | none | off | 1,300 m |
| `overlap-a` | 40.76536 | 150 | none | off | 2,050 m |
| `overlap-b` | 40.76401 | 150 | none | off | 2,200 m |
| `dwell-stop` | 40.75770 | 100 | 0.25 | on | 2,900 m |

Each edge is more than 1.2 km from the fixture, so the 1,000 m nearby sync of the other tests never sees one. The nearby-sync journey relies on these distances too. The server returns the geofences whose edge is within 1,000 m of the fix, and every edge below is at least 100 m from that line, so the layout doesn't depend on how it clips its search. `RadarE2EScenarioTests` checks it. Edge distance in metres:

| From | `entry-exit` | `overlap-a` | `overlap-b` | `dwell-stop` |
|---|---|---|---|---|
| The fixture | 1,200 | 1,900 | 2,050 | 2,800 |
| The `entry-exit` centre | inside | 600 | 750 | 1,500 |
| 75 m south of the `overlap-a` centre | 725 | inside | inside | 675 |

Moving a fixture, or adding another geofence within 1 km of a stop, changes what the journey expects. The staging test project must also keep its nearby search at 1,000 m (the `dangerousUnlimitedRadiusNearbyGeofenceSearch` setting off) and have no more than about 15 other enabled geofences within 1 km of a stop, or the exact sets won't match. `overlap-a` and `overlap-b` overlap: their centres are 150 m apart. `dwell-stop`, with a dwell threshold and stop detection, is for `testForegroundStopInsideDwellStopGeofenceStopsAndDwellsOnce`.

That test also needs **Dwelled in geofence** ticked under the project's geofence event types in the dashboard settings. The server drops every event type the project hasn't selected, and a project that never saved its selection gets only entry and exit, so without it no `user.dwelled_in_geofence` ever arrives.

Before it moves the device, the movement precheck reads each geofence its journey uses and fails with `Staging fixtures missing:` when one is gone or edited. It fails a geofence that is disabled, and compares `dwellThreshold`, `stopDetection`, the radius, and the centre, which may differ by 1 m. A geofence that omits `enabled` counts as enabled.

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

`.github/workflows/e2e.yml` runs this scheme against staging in two lanes: on BrowserStack real devices, one each on iOS 15, 16, 17, 18, 26 and 27, and on an iOS 26.2 simulator on the CI runner. It runs:

- on a PR with the `run-e2e` label, when the label is added and on each push after that: the simulator lane only
- on each push to `master`, after the merge queue merges: the simulator lane only
- every night at 07:00 UTC: both lanes with `custom` tracking options, whether or not `master` changed
- on Tuesday and Thursday at 09:00 UTC: both lanes again with `preset` tracking options, two hours after the custom run, which gives that run time to finish first

The check is optional and never blocks merging. PRs from forks don't run it, because they don't get repository secrets.

To run it by hand, open the workflow in the Actions tab and choose **Run workflow**:

| Input | Effect |
|---|---|
| `target` | `staging` (default) or `production`. |
| `server_pr` | Optional. A `radarlabs/server` PR number. The tests run against that PR's preview API, `https://api-server-pr-<n>.use1.radar-staging.com`, with the staging key. Wait for the PR's preview deployment to finish first. Staging only. |
| `runner` | `both` (default), `browserstack` or `simulator`. `both` runs the two lanes in parallel, and the simulator lane runs only when `ios_26` is ticked. `simulator` alone runs only the iOS 26.2 simulator lane on the CI runner. |
| `ios_15`, `ios_16`, `ios_17`, `ios_18`, `ios_26`, `ios_27` | One box per iOS version and its device: iPhone 13, 14, 15, 16, 17 Pro and 18 Pro. All are ticked by default. Untick a box to skip that version. At least one must stay ticked. |
| `tests` | Optional. Comma-separated test classes or `class/test` ids. Empty runs the whole suite. A pasted `RadarSDKE2EPermissionUITests/` prefix is fine. An unknown id fails the run before the build. |
| `tracking_options` | `custom` (default) runs the tracking tests with a 10 s timer and a 5 s sync interval. `preset` runs them with the SDK presets: 30 s for `continuous` and 2.5 min for `responsive`. Only manual runs choose it. PR and push runs use `custom`, and the nightlies use the options listed above. |

For example:

- Only iOS 26: tick only `ios_26`.
- iOS 18 and 27: tick only `ios_18` and `ios_27`.
- One class: set `tests` to `RadarTrackOncePermissionUITests`.
- One test: set `tests` to `RadarTrackingPermissionUITests/testStopTrackingStopsTracks`.

The simulator lane covers iOS 26 only. With `runner: simulator` alone it takes every box ticked, or only `ios_26`. `tests` works on both lanes.

When the simulator tests fail, the lane saves the simulator's log since the tests started for `locationd`, `tccd`, `RadarE2ETestHost` and `SpringBoard` as the `e2e-simulator-log` artifact of the run. Read it with `permissionSteps` when a permission prompt never came.

A run that skips an iOS version or sets `tests` is tagged `[partial]` in its GitHub run title, BrowserStack build and Testmo run. A nightly run is tagged `[nightly]` and a `preset` run `[preset]` in its BrowserStack build and Testmo run. Other runs keep their usual names.

Use `preset` to check the suite under production intervals, for example before a release or when a timing change in the SDK is suspected. Preset runs are long: each lane's job allows 120 minutes and BrowserStack 105 minutes, and the BrowserStack lane holds the single BrowserStack queue meanwhile. Narrow it with `tests` (for example `RadarTrackingPermissionUITests`) and one iOS box. The Selection summary shows `Tracking options: preset` on those runs.

### BrowserStack

The workflow builds the host app and test runner for devices without signing them; BrowserStack re-signs both. `.github/scripts/run-browserstack-e2e.sh` uploads both, starts one BrowserStack build on every selected device with the fixture location spoofed, and waits for it. The run summary opens with a Selection section, from the start job, that lists the devices and tests the run covers. The BrowserStack job adds each device's result and a link to the BrowserStack build. On a fresh launch, a low-accuracy (kilometre) `trackOnce` got either a real coarse fix from BrowserStack's lab, about 5 km accuracy, or no fix at all (`ERROR_LOCATION`). On iOS 16.4 and later, each test sets the fixture as the device location with `XCUIDevice.shared.location`. The tracking tests skip below iOS 16.4, because they need it too, so those devices run only the `trackOnce` tests. `testStartTrackingResponsiveWithAlwaysSetsBubbleGeofence` and `RadarMovementUITests` run only in the simulator lane; on BrowserStack devices they skip. The job fails unless every selected device passes. A device whose selected tests all skip doesn't fail it.

The plan's parallels fit one build at a time, so BrowserStack runs wait in one queue (`queue: max`) and start one at a time, oldest first. BrowserStack runs come from the nightly and from manual runs. A new run doesn't cancel an earlier one; both run in turn, so a manual BrowserStack run started during the nightly waits for it. Only the BrowserStack lane waits in that queue (`e2e-browserstack`). The simulator lane has no concurrency group, so it never queues behind BrowserStack.

It reads the BrowserStack App Automate credentials from the `BROWSERSTACK_USERNAME` and `BROWSERSTACK_ACCESS_KEY` repository secrets.

To run it from your Mac, build for devices, then run the script with the four environment variables it lists at the top:

```sh
xcodebuild -project RadarSDK.xcodeproj -scheme RadarSDKE2EPermissionUITests \
  -sdk iphoneos -destination 'generic/platform=iOS' -derivedDataPath .build/e2e \
  CODE_SIGNING_ALLOWED=NO build-for-testing

.github/scripts/run-browserstack-e2e.sh .build/e2e/Build/Products/Debug-iphoneos
```

To narrow the run, set `DEVICES` and `ONLY_TESTING` to JSON arrays. By default it runs every device and the whole suite. `DEVICES` names are `<device>-<iOS major>`, such as `["iPhone 17 Pro-26"]`. `ONLY_TESTING` takes `Class/test` ids, such as `["RadarTrackOncePermissionUITests/testTrackOnceAfterAllowOnce"]`.

To run the tracking tests with the SDK presets, set `RADAR_E2E_TRACKING_OPTIONS=preset`. The default is `custom`. A preset run can outlast the default 80 minutes the script waits for a build, so also set `TIMEOUT_SECONDS`, for example `6300`.

The workflow builds the API URL itself and never takes a key or URL as an input, because inputs are public in this repository. Each target reads its key from a secret:

| Target | GitHub environment | Secret |
|---|---|---|
| `staging` | `staging` | `RADAR_E2E_STAGING_PUBLISHABLE_TEST_KEY` |
| `production` | `production` | `RADAR_E2E_PRODUCTION_PUBLISHABLE_TEST_KEY` |
| `staging`, simulator lane only | `staging` | `RADAR_E2E_STAGING_SECRET_TEST_KEY` |

Set the production secret on the `production` environment only. Restrict that environment to the `master` branch and require a reviewer, so no other branch can read the key. The production test project needs the same SDK configuration as the staging one (see Setup).

`RADAR_E2E_STAGING_SECRET_TEST_KEY` is the staging test project's secret key, which starts with `prj_test_sk_`. The simulator lane passes it to the tests as `RADAR_E2E_SECRET_KEY` (the `TEST_RUNNER_` prefix is stripped), and only on staging runs. The host app and the BrowserStack lane never get it. `RadarMovementUITests` reads it, so a staging simulator run without it fails that class. A silent skip would fake a green run.

### Testmo

Each CI run reports its results to the Native SDKs project in Testmo, after failed tests too. Each lane uploads its JUnit files as an artifact. The report job runs after both lanes, even when one fails, and runs `.github/scripts/report-e2e-to-testmo.sh`. Only when there are results does it create one automation run, with source `radar-sdk-ios-e2e` and the **iOS SDK** configuration, add the results of the lanes that ran, link the Actions run and, when a BrowserStack build was started, that build, and complete the run. Each JUnit file is a thread, with its name in the **Device** field: one per BrowserStack device and one for the simulator, `iOS 26.2 Simulator`. BrowserStack doesn't return failure messages, so a failed test links to its BrowserStack session.

Testmo gets whatever JUnit files the lanes uploaded, so a lane that fails before it writes results shows no thread in Testmo. Check the Actions run for it. A skipped or cancelled CI run, or one where no lane wrote results, creates no Testmo run. Re-running failed jobs reports to a new Testmo run.

The script then runs `testmo-link`, which links each test to the repository case named in the `@TestmoId:<case id>` comment above it (`.github/testmo-linking.yml`). When you add a test that covers a case, add that comment. A test that covers several cases stacks one `@TestmoId` comment per case, consecutively, directly above the `func`, as `testTrackOnceWithEachAccuracyAfterAllowWhileUsing` does. Testmo records one result for such a test, linked to all its cases. The failing form is named by its XCTest activity, not in the Testmo row. A test with no comment still reports, unlinked.

It reads a Testmo API token from the `TESTMO_API_KEY` repository secret.

## Add a test

A new `trackOnce` form that needs only Allow While Using is one more entry in the relaunch list of `testTrackOnceWithEachAccuracyAfterAllowWhileUsing`. That test answers the prompt once, and its first activity checks the plain run right after the prompt. Each form in the list gets its own `relaunch(_:form:)` and its own `XCTContext.runActivity(named:)`, so a failure names the form. A permutation with a different prompt answer is its own test in `RadarTrackOncePermissionUITests`: call `run(.trackOnce, request:answers:form:)`, then `assertForegroundSuccess`. Pass `source:` when the form reports a source other than `FOREGROUND_LOCATION`, as `trackOnce(location:)` does. `testTrackOnceAfterAllowOnce` shows the pattern.

The UI test passes the form to the host as JSON in `RADAR_E2E_TRACK_ONCE_FORM`. When the variable is absent, the host runs `trackOnce()`.

To test a new `trackOnce` form, add a case to `RadarE2ETrackOnceForm` and handle it in `RadarE2ESDK.trackOnce(form:)`. If the form reports a different source, add it to `RadarE2ESDK.expectedSource(for:)`.

To add a permission journey, follow these steps:

1. Add a case to `RadarE2EScenario`.
2. Handle that case in `RadarE2ESDK.run(_:form:trackingForm:progress:)`.
3. Call `run(_:request:answers:)` from a subclass of `RadarE2EPermissionUITestCase`.

To add a tracking journey, follow these steps:

1. Add a case to `RadarE2ETrackingPreset` or `RadarE2ETrackingScript`, and handle it in `RadarE2ESDK`.
2. In `RadarTrackingPermissionUITests`, call `launch(_:request:answers:environment:)` with the form in `RADAR_E2E_TRACKING_FORM`, then `result(of:within:where:)` for each thing the test waits for.
3. Wait on a condition with a deadline. To show something never happens, call `laterResult(of:after:seconds:)` with a window longer than one tracking interval, and assert on the snapshot it returns. The wait is on the host's `elapsed`, so a host that stopped publishing fails it. Never sleep.

To add a movement journey, add a test to `RadarMovementUITests`. Call `launchJourney(_:fixtures:on:)`, which checks the fixtures and waits for the first track, and move the device with its `jumpAndWalk(_:from:through:)` (or `walk(_:from:through:)` to walk the whole way) `hold(_:form:for:)` and `waitForTrack(_:after:near:stopped:within:)`. Add a geofence it needs to `RadarE2EConfiguration` and to the Movement fixtures table, and make it on the staging test project.

To add a command the host runs, follow these steps:

1. Add a case to `RadarE2ECommand`, with its URL in `url` and its parse in `init?(url:)`, and a test for both in `RadarE2EScenarioTests`.
2. Handle the case in `RadarE2ESDK.perform(commandURL:)`.
3. In a UI test, call `send(_:to:after:)` with the latest snapshot, and assert on the snapshot and ack it returns.
