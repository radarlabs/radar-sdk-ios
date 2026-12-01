#!/usr/bin/env bash
# Runs RadarSDKE2EPermissionUITests on BrowserStack real devices, one per supported iOS version,
# and fails unless every device passes.
#
# Usage: run-browserstack-e2e.sh <Debug-iphoneos products dir from build-for-testing>
# Env:   BROWSERSTACK_USERNAME, BROWSERSTACK_ACCESS_KEY, RADAR_E2E_BASE_URL, RADAR_E2E_PUBLISHABLE_KEY
#        BUILD_NAME (optional), GITHUB_STEP_SUMMARY (optional, set by Actions)
set -euo pipefail

PRODUCTS=${1:?Pass the Debug-iphoneos products directory}
: "${BROWSERSTACK_USERNAME:?}" "${BROWSERSTACK_ACCESS_KEY:?}" "${RADAR_E2E_BASE_URL:?}" "${RADAR_E2E_PUBLISHABLE_KEY:?}"

API=https://api-cloud.browserstack.com/app-automate/xcuitest/v2
DEVICES='["iPhone 13-15", "iPhone 14-16", "iPhone 15-17", "iPhone 17 Pro-26", "iPhone 18 Pro-27"]'
FIXTURE_LOCATION=40.78382,-73.97536
POLL_SECONDS=15
TIMEOUT_SECONDS=1800

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# The credentials go to curl through a config file on stdin, so they never appear in argv.
bs() {
  printf 'user = "%s:%s"\n' "$BROWSERSTACK_USERNAME" "$BROWSERSTACK_ACCESS_KEY" \
    | curl --silent --show-error --config - "$@"
}

# Prints field $1 of the JSON on stdin, or fails with BrowserStack's error message.
field() {
  local response
  response=$(cat)
  jq -er ".$1" <<<"$response" 2>/dev/null && return
  echo "::error::BrowserStack: $(jq -r '.message // .error // "no response"' <<<"$response" 2>/dev/null)" >&2
  return 1
}

mkdir "$WORK/Payload"
cp -R "$PRODUCTS/RadarE2ETestHost.app" "$WORK/Payload/"
(cd "$WORK" && zip -qr RadarE2ETestHost.ipa Payload)
(cd "$PRODUCTS" && zip -qr --symlinks "$WORK/Runner.zip" RadarSDKE2EPermissionUITests-Runner.app)

APP_URL=$(bs -X POST "$API/app" -F "file=@$WORK/RadarE2ETestHost.ipa" | field app_url)
SUITE_URL=$(bs -X POST "$API/test-suite" -F "file=@$WORK/Runner.zip" | field test_suite_url)

BUILD_ID=$(jq -n \
  --arg app "$APP_URL" --arg suite "$SUITE_URL" --argjson devices "$DEVICES" \
  --arg location "$FIXTURE_LOCATION" --arg name "${BUILD_NAME:-local}" \
  --arg url "$RADAR_E2E_BASE_URL" --arg key "$RADAR_E2E_PUBLISHABLE_KEY" \
  '{app: $app, testSuite: $suite, devices: $devices, gpsLocation: $location,
    project: "radar-sdk-ios-e2e", buildName: $name, video: true, deviceLogs: true,
    setEnvVariables: {RADAR_E2E_BASE_URL: $url, RADAR_E2E_PUBLISHABLE_KEY: $key}}' \
  | bs -X POST "$API/build" -H 'Content-Type: application/json' --data @- | field build_id) || {
  # A plan without App Automate rejects every app with BROWSERSTACK_INVALID_APP_URL.
  echo "::error::BrowserStack plan: $(bs https://api-cloud.browserstack.com/app-automate/plan.json | jq -r .automate_plan)"
  exit 1
}

DASHBOARD_URL="https://app-automate.browserstack.com/dashboard/v2/builds/$BUILD_ID"
echo "BrowserStack build: $DASHBOARD_URL"

deadline=$((SECONDS + TIMEOUT_SECONDS))
while :; do
  # input_capabilities echoes setEnvVariables, key included, so drop it before anything is kept.
  STATUS=$(bs "$API/builds/$BUILD_ID" | jq 'del(.input_capabilities)')
  case $(jq -r .status <<<"$STATUS") in
    queued | running) ;;
    *) break ;;
  esac
  if ((SECONDS > deadline)); then
    echo "::error::BrowserStack build $BUILD_ID didn't finish in $((TIMEOUT_SECONDS / 60)) minutes: $DASHBOARD_URL"
    exit 1
  fi
  sleep "$POLL_SECONDS"
done

REPORT=$(jq -r --arg url "$DASHBOARD_URL" '
  "BrowserStack build: [\(.id)](\($url))\n",
  "| Device | iOS | Result | Passed | Failed |",
  "|---|---|---|---|---|",
  (.devices[] | .device as $d | .os_version as $os | .sessions[]
    | "| \($d) | \($os) | \(.status) | \(.testcases.status.passed) | \(.testcases.count - .testcases.status.passed) |")
' <<<"$STATUS")
echo "$REPORT"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then echo "$REPORT" >>"$GITHUB_STEP_SUMMARY"; fi

FAILED=$(jq -r '.devices[] | .device as $d | .os_version as $os | .sessions[]
  | select(.status != "passed") | "\($d) (iOS \($os)): \(.status)"' <<<"$STATUS")
if [ "$(jq -r .status <<<"$STATUS")" != passed ] || [ -n "$FAILED" ]; then
  while IFS= read -r line; do
    [ -n "$line" ] && echo "::error::$line. See $DASHBOARD_URL"
  done <<<"$FAILED"
  exit 1
fi
