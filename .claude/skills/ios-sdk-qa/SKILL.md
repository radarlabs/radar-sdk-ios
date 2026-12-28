---
name: ios-sdk-qa
description: Build the Radar iOS SDK's Example app, run it on a simulator and on a plugged-in iPhone, drive the SDK and check the requests, responses and logs. Use to hand-test an SDK change or PR, or to reproduce an SDK bug.
---

# Hand-testing the iOS SDK

Drive the Example app and check what the SDK sent, what it got back and what it told the app. Run every command
from the repo root, in one shell session or with the variables set again.

1. Build (section 1) and run the cases on a simulator against **staging**, which has the latest server changes (section 3).
2. Switch to the fake API for the cases staging cannot give you, such as errors and odd answers.
3. Run the main cases again on a real iPhone whenever one is plugged in (section 4). Without one, say which cases were not
   run on a real phone.

This repo is public. Never put keys, tokens, install IDs, a phone's name or its real location in a commit, PR or
comment.

## 1. Build

```bash
export QA="${TMPDIR:-/tmp}/ios-sdk-qa"
mkdir -p "$QA/override"
git submodule update --init --recursive
SIM=$(xcrun simctl create sdk-qa "iPhone 17") && echo "$SIM" > "$QA/sim"
xcrun simctl boot "$SIM" && xcrun simctl bootstatus "$SIM" -b > /dev/null
xcodebuild -project Example/Example.xcodeproj -scheme Example -configuration Debug -destination "id=$SIM" \
  -derivedDataPath "$QA/dd" -skipMacroValidation build > "$QA/build.log" 2>&1; grep -E ': error:|^error:|\*\* BUILD' "$QA/build.log"
```

- A first build takes 1 to 3 minutes. Do not add `-sdk`: it conflicts with `-destination`.
- To compare with the base branch, build it in its own worktree with its own `QA` folder and simulator. If Xcode rejects an
  old commit's iOS version, add `IPHONEOS_DEPLOYMENT_TARGET=15.0` to the command.
- Prove which build you installed: find a string only your change has with
  `grep -rac '<string>' "$QA/dd/Build/Products/Debug-iphonesimulator/Example.app" | grep -v ':0'`.

## 2. Pick a device tool

Use any tool that can launch an app, list its elements and tap. The Tests tab has one button per SDK call, named after
it, such as `trackOnce`. Only the Tracking panel starts open. Tap a panel's name to open it, and scroll to see the rest.
Answer the notification prompt first: the first `trackOnce` waits behind it.

**No button for what you need?** Add a temporary `ActionButton` to a file in `Example/Example/Panels`, build again, then
undo it with `git checkout`. Do not write your own app or test host. The unit tests have no host app, so checks that need
the real notification or location system belong here.

## 3. Simulator, and which server to use

| Server | Use it for |
| --- | --- |
| Staging (default) | Every case the real API can answer |
| Fake API | Errors, broken answers, SDK settings, and reading the exact requests |
| Local Radar server | A server change that is not on staging yet. Needs access to Radar's private server repo |

```bash
SIM=$(cat "$QA/sim")
setting() { xcrun simctl spawn "$SIM" defaults write io.radar.iosexample "settings.$1" "$2"; }
xcrun simctl install "$SIM" "$QA/dd/Build/Products/Debug-iphonesimulator/Example.app"
xcrun simctl privacy "$SIM" grant location-always io.radar.iosexample
xcrun simctl location "$SIM" set 40.78382,-73.97536
```

Run one of these, then launch `io.radar.iosexample`. Settings are read only at launch, so relaunch after changing one. The
Debug tab's `radar-env` line shows the environment in use.

```bash
# staging: ask the user to export a test publishable key, or to save one in the Tests tab's gear. Never print it.
setting environment staging; setting publishableKey.staging "$RADAR_STAGING_KEY"

# fake API
python3 .claude/skills/ios-sdk-qa/fake_api.py 8099 RadarSDKTests/Resources "$QA" 2> "$QA/api.log" &
setting environment local; setting localURL http://localhost:8099; setting publishableKey.local prj_test_pk_fake

# local Radar server: the server repo's server-qa skill starts it and makes the key it calls PK
setting environment local; setting localURL http://localhost:8081; setting publishableKey.local "$PK"
```

The SDK logs requests only when the project's log level on that server is `debug`. A new local project has none, so read
the server's own log instead.

**Verified calls need the server's own fraud key.** The app encrypts them with the production key. On staging that gives
`400 Invalid encrypted request body.` until the user pastes the staging public key for iOS into the gear's fraud public
key field. Each platform has its own key, so do not guess. A local server has no fraud keys unless you set them, and
answers `503`.

**Never use production** unless the user asks for it. Two things reach it anyway: the app's key check sends the current
key to staging and production once at launch, and `trackVerified` retries on a fixed production host when it gets no
Radar answer from `/v1/config`. So do not stop a server, or make the fake API fail `config`, while testing verified
calls. A `401` you cannot explain on a verified call is often that retry. Test the failover in a unit test.

### Fake API

**Change an answer.** The fake API replies with the unit tests' fixtures. To replace one, save a file named
`<route>.<status>.json`. It applies to the next request; delete it to undo. The text does not have to be JSON, so you can
send an empty, cut-off or HTML answer too.

```bash
echo '{"meta":{"code":500}}' > "$QA/override/track.500.json"
```

**Change an SDK setting.** Put it in `config.200.json` and relaunch. Keep `logLevel` at `debug`, or the logs stop.

```bash
echo '{"meta":{"code":200,"sdkConfiguration":{"logLevel":"debug","useSwiftLocationManagerV2":true}}}' \
  > "$QA/override/config.200.json"
```

## 4. Plugged-in iPhone

Pick a physical iPhone whose state is `connected`. If there are several, ask which one to use. Installing replaces the
Example app that is on it, so tell the user first. Their saved settings stay.

```bash
xcrun devicectl list devices | grep physical
PHONE=<udid>
xcodebuild -project Example/Example.xcodeproj -scheme Example -configuration Debug -destination "id=$PHONE" \
  -derivedDataPath "$QA/dd" -skipMacroValidation build > "$QA/build-phone.log" 2>&1; grep -E ': error:|^error:|\*\* BUILD' "$QA/build-phone.log"
xcrun devicectl device install app --device "$PHONE" "$QA/dd/Build/Products/Debug-iphoneos/Example.app"
xcrun devicectl device process launch --console --terminate-existing -e '{"OS_ACTIVITY_DT_MODE":"enable"}' \
  --device "$PHONE" -- io.radar.iosexample -settings.environment staging > "$QA/phone.log" 2>&1 &
```

- The phone must be unlocked. `Locked` in the output means it was not: ask the user, then launch again.
- `phone.log` gets the SDK's logs while that command runs, and stopping it closes the app. Request and response bodies
  need the project's SDK log level at `debug`. The log can hold the key and the phone's location, so never paste it.
- `-settings.environment staging` applies to that launch only. The `radar-env` line must say `env = Staging`. If it says
  `key = (none)`, ask the user to save a staging test key in the Tests tab's gear, under Environment.
- If signing fails, the user must add an Apple account for the project's team in Xcode. Do not change the team.
- Most device tools cannot tap a physical iPhone. Then ask the user to tap, one short list at a time, and read the log.
- The fake API listens on this Mac only, so the phone cannot use it. Do not change the Mac's firewall to get around that.

## 5. Check what happened

```bash
jq -r '"\(.method) \(.path[:60]) \(.status)"' "$QA/requests.jsonl"
jq -r 'select(.path == "/v1/track").body' "$QA/requests.jsonl" | jq '{source, foreground, latitude, longitude}'
xcrun simctl spawn "$SIM" log show --last 2m --info --debug --style compact \
  --predicate 'subsystem == "io.radar.iosexample" AND category == "RadarSDK"' | grep -E 'API response|error' | cut -c1-300
```

For each case, check all three: the request, the logged response, and what the app's Debug tab says the callback got.
`requests.jsonl` is the fake API's; on staging, read the requests from the SDK's log. A request can take a few seconds, so
wait for it before you say that none was sent. The body of a verified request is encrypted: check its fields in unit tests.

**Verified and Reveal responses** come in the formats that `MIGRATION.md` lists, set per project on the server. Check that
`format` matches the setting and that JWE and ID responses leave user, event and risk fields empty. Long-press the result
in the Debug tab to copy the JSON that an app would send its backend.

**When a public method or type changes,** check that code written for the old one still compiles. This takes seconds, and
the unit tests miss it. Write the call as an app would, with a callback and with `await`, and run it on both builds:

```bash
cat > "$QA/caller.swift" <<'END'
import RadarSDK
func callback() { Radar.ipGeocode { status, address, proxy in print(status, address as Any, proxy) } }
func awaited() async { let (status, _, _) = await Radar.ipGeocode(); print(status) }
END
xcrun swiftc -typecheck -target arm64-apple-ios17.0-simulator -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  -F "$QA/dd/Build/Products/Debug-iphonesimulator" "$QA/caller.swift" 2>&1 | grep error:
```

Run only the unit tests for what changed:

```bash
xcodebuild test -scheme RadarSDK -workspace Example/Example.xcodeproj/project.xcworkspace -destination "id=$SIM" \
  -derivedDataPath "$QA/dd" -skipMacroValidation -only-testing:RadarSDKTests/RadarConfigTests > "$QA/test.log" 2>&1
grep -E ': error:|^error:|Test run with|Executed|\*\* TEST' "$QA/test.log"
```

Swift Testing suites report on the `Test run with` line and XCTest classes on the `Executed` line. If both say 0 tests,
the name was wrong, even when the run succeeded.

## 6. Known variants

Settings and kinds of data that change how the same code behaves. Give each one the change touches a case. Add a line
here when a bug turns out to need one.

- **Objective-C or Swift.** `useSwiftLocationManagerV2` and `useSwiftVerificationManager` in the SDK config switch to a
  second implementation of the same behaviour. Test with each on and off.
- **SDK config.** Every key in `RadarSdkConfiguration.swift`, both missing and present, and keys the SDK does not know.
- **Permissions.** Location: not asked, denied, while using, always, and approximate only. Notifications and Bluetooth: on
  and off.
- **App state.** Foreground, background, and relaunched after being killed. Saved settings must survive a relaunch.
- **Upgrade.** Install the old build, use it, then install the new one over it, so the new code reads the old saved data.
- **App group.** The Example app stores SDK settings in an app group. Many apps do not.
- **Data from the server.** Geofence metadata that holds text, a number, a list or an object, and a missing or unknown value.
- **iOS limits.** iOS keeps 20 region and 64 pending notifications for the whole app, including the app's own.
- **Tracking options.** Each preset, `replay` set to `none`, `stops` and `all`, and each `sync` value.
- **Callers.** Swift and Objective-C apps see different names and optionals for the same call.
- **iOS version.** The oldest version the change can run on, as well as the newest.

## 7. Limits

- A simulator has no Bluetooth and does not run in the background like a phone does. Anything that needs beacons, real
  movement or a verified result with `passed` true needs a real phone.
- Say where each location came from: set by you, mocked by the app, or the phone's own. Stay miles inside one state, because
  a verified result expires sooner near a border. For a geofence case, look up its centre and radius first: a point across
  the street can still be inside.
- Saved settings can take about 10 seconds to reach disk. Wait that long before you kill the app to test a relaunch.
- The fake API does not check requests or link them to each other. Whether the real API accepts a new field needs staging.
- A change that breaks apps on an older SDK version is a finding, even when the new version works.
- The live E2E tests need a staging project: see `RadarSDKE2ETests/README.md`.

## 8. Clean up

Delete only the simulator you made. `requests.jsonl` and `phone.log` can hold a real location, so remove them too.

```bash
kill $(lsof -ti tcp:8099 -sTCP:LISTEN)   # only if you started the fake API
xcrun simctl delete "$(cat "$QA/sim")"
rm -r "${TMPDIR:-/tmp}/ios-sdk-qa"
git status --short
```

Stop a local server only if you started it. Tell the user that the phone still has your build of the Example app.

## 9. Changing this skill

1. Run every command before you add it.
2. Add a step only if the repo does not make it obvious and it would cost the next person real time.
3. Fix or delete a stale line instead of adding a workaround.
4. `fake_api.py` is also in radar-sdk-android's `android-sdk-qa`. Change both.
