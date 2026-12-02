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
export RADAR_E2E_BASE_URL RADAR_E2E_PUBLISHABLE_KEY # jq reads them from its environment, not argv

API=https://api-cloud.browserstack.com/app-automate/xcuitest/v2
DEVICES='["iPhone 13-15", "iPhone 14-16", "iPhone 15-17", "iPhone 17 Pro-26", "iPhone 18 Pro-27"]'
FIXTURE_LOCATION=40.78382,-73.97536
POLL_SECONDS=15
TIMEOUT_SECONDS=1800

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# The credentials reach curl through a config file descriptor, so they never appear in argv,
# and stdin stays free for a request body. -q must come first to skip ~/.curlrc.
bs() {
  curl -q --silent --show-error \
    --config <(printf 'user = "%s:%s"\n' "$BROWSERSTACK_USERNAME" "$BROWSERSTACK_ACCESS_KEY") "$@"
}

# Prints field $1 of the JSON on stdin, or fails with BrowserStack's error message.
field() {
  local response
  response=$(cat)
  jq -er ".$1 | select(type == \"string\" and length > 0)" <<<"$response" 2>/dev/null && return
  echo "::error::BrowserStack: $(jq -r '.message // .error // "no response"' <<<"$response" 2>/dev/null)" >&2
  return 1
}

mkdir "$WORK/Payload"
cp -R "$PRODUCTS/RadarE2ETestHost.app" "$WORK/Payload/"
(cd "$WORK" && zip -qr RadarE2ETestHost.ipa Payload)
(cd "$PRODUCTS" && zip -qr --symlinks "$WORK/Runner.zip" RadarSDKE2EPermissionUITests-Runner.app)

APP_URL=$(bs --max-time 600 -X POST "$API/app" -F "file=@$WORK/RadarE2ETestHost.ipa" | field app_url)
SUITE_URL=$(bs --max-time 600 -X POST "$API/test-suite" -F "file=@$WORK/Runner.zip" | field test_suite_url)

BUILD_ID=$(jq -n \
  --arg app "$APP_URL" --arg suite "$SUITE_URL" --argjson devices "$DEVICES" \
  --arg location "$FIXTURE_LOCATION" --arg name "${BUILD_NAME:-local}" \
  '{app: $app, testSuite: $suite, devices: $devices, gpsLocation: $location,
    project: "radar-sdk-ios-e2e", buildName: $name, video: true, deviceLogs: true,
    setEnvVariables: {RADAR_E2E_BASE_URL: env.RADAR_E2E_BASE_URL,
                      RADAR_E2E_PUBLISHABLE_KEY: env.RADAR_E2E_PUBLISHABLE_KEY}}' \
  | bs --max-time 60 -X POST "$API/build" -H 'Content-Type: application/json' --data @- | field build_id)

DASHBOARD_URL="https://app-automate.browserstack.com/dashboard/v2/builds/$BUILD_ID"
echo "BrowserStack build: $DASHBOARD_URL"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  printf 'BrowserStack build: [%s](%s)\n\n' "$BUILD_ID" "$DASHBOARD_URL" >>"$GITHUB_STEP_SUMMARY"
fi

# The requested matrix, not the response, decides coverage, so a device BrowserStack drops still fails.
report() {
  jq --argjson devices "$DEVICES" '
    def cell: if . == null then "—" else tostring end;
    def find($name; $major):
      [(.devices // [])[] | select(.device == $name and ((.os_version // "" | tostring | split(".")[0]) == $major))];
    . as $build
    | [$devices[] | capture("^(?<name>.*)-(?<major>[0-9]+)$") as {$name, $major}
      | ($build | find($name; $major)) as $found
      | ($found | map(.sessions // []) | add | first) as $s
      | ($s.testcases.status // {}) as $t
      | (if $s == null then "not run"
         elif $s.status != "passed" then ($s.status // "unknown")
         elif (($s.testcases.count | numbers) // 0) > 0 then "passed"
         else "no tests ran" end) as $result
      | {result: $result, label: "\($name) (iOS \($major))",
         row: "| \($name) | \($found[0].os_version | cell) | \($result) | \($t.passed | cell) | \(
           [$t.failed, $t.error, $t.timedout] | map(values) | if length == 0 then null else add end | cell) |"}]
    | {report: (["| Device | iOS | Result | Passed | Failed |", "|---|---|---|---|---|"] + map(.row) | join("\n")),
       failures: (map(select(.result != "passed") | "\(.label): \(.result)")
         + (if $build.status == "passed" then [] else ["BrowserStack build status: \($build.status // "unknown")"] end))}'
}

# Prints the build status minus input_capabilities, which echoes setEnvVariables, key included.
# curl truncates an --output file on each retry, so jq never sees a retried body glued to a partial one.
build_status() {
  local raw=$WORK/status.json rc=0
  bs --fail --retry 5 --retry-all-errors --retry-delay 5 --max-time 30 --output "$raw" "$API/builds/$BUILD_ID" || rc=$?
  if [ "$rc" = 0 ]; then jq -e 'del(.input_capabilities)' "$raw" || rc=$?; fi
  rm -f "$raw"
  return "$rc"
}

deadline=$((SECONDS + TIMEOUT_SECONDS))
while :; do
  if ! STATUS=$(build_status); then
    echo "::error::BrowserStack build $BUILD_ID status is unavailable: $DASHBOARD_URL"
    exit 1
  fi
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

RESULT=$(report <<<"$STATUS")
REPORT=$(jq -r .report <<<"$RESULT")
echo "$REPORT"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then echo "$REPORT" >>"$GITHUB_STEP_SUMMARY"; fi

FAILED=$(jq -r '.failures[]' <<<"$RESULT")
if [ -n "$FAILED" ]; then
  while IFS= read -r line; do echo "::error::$line. See $DASHBOARD_URL"; done <<<"$FAILED"
  exit 1
fi
