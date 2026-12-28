---
name: ios-sdk-qa
description: Build the Radar iOS SDK's Example app, run it on a simulator and on a plugged-in iPhone, drive the SDK and check the requests, responses and logs. Use to hand-test an SDK change or PR, or to reproduce an SDK bug.
---

# Hand-testing the iOS SDK

Drive the Example app and check what the SDK sent, what it got back and what it told the app. Run every command
from the repo root, in one shell session or with the variables set again.

| Device | Server | Use it for |
| --- | --- | --- |
| Simulator | Fake API (section 3) | Every case: you choose each answer and read each request |
| Plugged-in iPhone | Staging (section 4) | The main cases again, and whatever a simulator cannot do |

Use the iPhone too whenever one is plugged in. Without one, say which cases were not run on a real phone.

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
- Prove which build you installed: find a string only your change has with
  `grep -rac '<string>' "$QA/dd/Build/Products/Debug-iphonesimulator/Example.app" | grep -v ':0'`.

## 2. Pick a device tool

Use any tool that can launch an app, list its elements and tap. The Tests tab has one button per SDK call, named after
it, such as `trackOnce`. Only the Tracking panel starts open. Tap a panel's name to open it, and scroll to see the rest.

## 3. Simulator with the fake API

```bash
SIM=$(cat "$QA/sim") PORT=8099
python3 .claude/skills/ios-sdk-qa/fake_api.py $PORT RadarSDKTests/Resources "$QA" 2> "$QA/api.log" &
xcrun simctl install "$SIM" "$QA/dd/Build/Products/Debug-iphonesimulator/Example.app"
xcrun simctl spawn "$SIM" defaults write io.radar.iosexample settings.environment local
xcrun simctl spawn "$SIM" defaults write io.radar.iosexample settings.localURL "http://localhost:$PORT"
xcrun simctl spawn "$SIM" defaults write io.radar.iosexample settings.publishableKey.local prj_test_pk_fake
xcrun simctl privacy "$SIM" grant location-always io.radar.iosexample
xcrun simctl location "$SIM" set 40.78382,-73.97536
```

Launch `io.radar.iosexample` and answer the notification prompt. These settings are read only at launch, so relaunch
after changing one. At launch the app also sends the fake key to staging and production once, to see where it works.

**Change an answer.** The fake API replies with the unit tests' fixtures. To replace one, save a file named
`<route>.<status>.json`. It applies to the next request; delete it to undo.

```bash
echo '{"meta":{"code":500}}' > "$QA/override/track.500.json"
```

**Change an SDK setting.** Put it in `config.200.json` and relaunch. Keep `logLevel` at `debug`, or the logs stop.

```bash
echo '{"meta":{"code":200,"sdkConfiguration":{"logLevel":"debug","useSwiftLocationManagerV2":true}}}' \
  > "$QA/override/config.200.json"
```

**Never let a verified config call fail.** When `trackVerified` gets no Radar answer from `/v1/config`, the SDK retries
on a fixed production host, whatever the environment. Do not stop the fake API or override `config` with an error while
testing verified calls. Test that failover in a unit test.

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
A request can take a few seconds, so wait for it in `requests.jsonl` before you say that none was sent. The body of a
verified request is encrypted: check its fields in unit tests.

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
- **Tracking options.** Each preset, `replay` set to `none`, `stops` and `all`, and each `sync` value.
- **Callers.** Swift and Objective-C apps see different names and optionals for the same call.
- **iOS version.** The oldest version the change can run on, as well as the newest.

## 7. Limits

- A simulator has no Bluetooth and does not run in the background like a phone does. Anything that needs beacons, real
  movement or a verified result with `passed` true needs a real phone.
- The fake API does not check requests or link them to each other. Whether the real API accepts a new field needs staging.
- The live E2E tests need a staging project: see `RadarSDKE2ETests/README.md`.

## 8. Clean up

Delete only the simulator you made. `requests.jsonl` and `phone.log` can hold a real location, so remove them too.

```bash
kill $(lsof -ti tcp:8099 -sTCP:LISTEN)
xcrun simctl delete "$(cat "$QA/sim")"
rm -r "${TMPDIR:-/tmp}/ios-sdk-qa"
git status --short
```

Tell the user that the phone still has your build of the Example app.

## 9. Changing this skill

1. Run every command before you add it.
2. Add a step only if the repo does not make it obvious and it would cost the next person real time.
3. Fix or delete a stale line instead of adding a workaround.
4. `fake_api.py` is also in radar-sdk-android's `android-sdk-qa`. Change both.
