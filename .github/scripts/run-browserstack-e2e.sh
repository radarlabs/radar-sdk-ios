#!/usr/bin/env bash
# Runs RadarSDKE2EPermissionUITests on BrowserStack real devices, one per selected iOS version,
# and fails unless every device passes.
#
# Usage: run-browserstack-e2e.sh <Debug-iphoneos products dir from build-for-testing>
# Env:   BROWSERSTACK_USERNAME, BROWSERSTACK_ACCESS_KEY, RADAR_E2E_BASE_URL, RADAR_E2E_PUBLISHABLE_KEY
#        BUILD_NAME (optional), GITHUB_STEP_SUMMARY and GITHUB_OUTPUT (optional, set by Actions)
#        JUNIT_DIR (optional): writes one JUnit file per device there
#        DEVICES (optional): JSON array of "<device>-<iOS major>" names, default every supported device
#        ONLY_TESTING (optional): JSON array of Class/test ids, default the whole suite
#        RADAR_E2E_TRACKING_OPTIONS (optional): "preset" runs the SDK presets, default "custom" (fast intervals)
#        TIMEOUT_SECONDS (optional): how long to wait for the build, default 4800
set -euo pipefail

PRODUCTS=${1:?Pass the Debug-iphoneos products directory}
: "${BROWSERSTACK_USERNAME:?}" "${BROWSERSTACK_ACCESS_KEY:?}" "${RADAR_E2E_BASE_URL:?}" "${RADAR_E2E_PUBLISHABLE_KEY:?}"
RADAR_E2E_TRACKING_OPTIONS=${RADAR_E2E_TRACKING_OPTIONS:-custom}
export RADAR_E2E_BASE_URL RADAR_E2E_PUBLISHABLE_KEY RADAR_E2E_TRACKING_OPTIONS # jq reads them from its environment, not argv

API=https://api-cloud.browserstack.com/app-automate/xcuitest/v2
DEVICES=${DEVICES:-$("$(dirname "$0")/resolve-e2e-selection.sh" default-devices)}
ONLY_TESTING=${ONLY_TESTING:-[]}
SELECTION=$(jq -nc --argjson devices "$DEVICES" --argjson only "$ONLY_TESTING" \
  '{devices: $devices} + (if $only == [] then {} else {"only-testing": $only} end)')
FIXTURE_LOCATION=40.78382,-73.97536
POLL_SECONDS=15
TIMEOUT_SECONDS=${TIMEOUT_SECONDS:-4800}
# Checked before any upload: bash evaluates an unchecked string in arithmetic, a leading zero reads as octal and a long one overflows.
if ! [[ $TIMEOUT_SECONDS =~ ^[1-9][0-9]{0,5}$ ]]; then
  echo "::error::TIMEOUT_SECONDS must be a whole number of seconds from 1 to 999999."
  exit 1
fi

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
  --arg app "$APP_URL" --arg suite "$SUITE_URL" --argjson selection "$SELECTION" \
  --arg location "$FIXTURE_LOCATION" --arg name "${BUILD_NAME:-local}" \
  '{app: $app, testSuite: $suite, gpsLocation: $location,
    project: "Radar SDK iOS E2E", customBuildName: $name, video: true, deviceLogs: true,
    setEnvVariables: {RADAR_E2E_BASE_URL: env.RADAR_E2E_BASE_URL,
                      RADAR_E2E_PUBLISHABLE_KEY: env.RADAR_E2E_PUBLISHABLE_KEY,
                      RADAR_E2E_TRACKING_OPTIONS: env.RADAR_E2E_TRACKING_OPTIONS}} + $selection' \
  | bs --max-time 60 -X POST "$API/build" -H 'Content-Type: application/json' --data @- | field build_id)

DASHBOARD_URL="https://app-automate.browserstack.com/dashboard/v2/builds/$BUILD_ID"
echo "BrowserStack build: $DASHBOARD_URL"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  printf 'BrowserStack build: [%s](%s)\n\n' "$BUILD_ID" "$DASHBOARD_URL" >>"$GITHUB_STEP_SUMMARY"
fi
# Set before the build finishes, so the Testmo step can link it after failed tests too.
if [ -n "${GITHUB_OUTPUT:-}" ]; then
  echo "build_url=$DASHBOARD_URL" >>"$GITHUB_OUTPUT"
fi

# The requested matrix, not the response, decides coverage, so a device BrowserStack drops still fails.
# A device whose selected tests all skip, as the tracking tests do below iOS 16.4, is not a failure.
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
      | (($s.testcases.count | numbers) // 0) as $count
      | (($t.passed // 0) + ($t.failed // 0) + ($t.error // 0) + ($t.timedout // 0)) as $ran
      | ($s.status == "skipped" and $count > 0 and $ran == 0 and ($t.skipped // 0) == $count) as $allSkipped
      | (if $s == null then "not run"
         elif $s.status != "passed" then ($s.status // "unknown")
         elif $count > 0 then "passed"
         else "no tests ran" end) as $result
      | {ok: ($result == "passed" or $allSkipped), result: $result, label: "\($name) (iOS \($major))",
         row: "| \($name) | \($found[0].os_version | cell) | \($result) | \($t.passed | cell) | \(
           [$t.failed, $t.error, $t.timedout] | map(values) | if length == 0 then null else add end | cell) |"}]
    | {report: (["| Device | iOS | Result | Passed | Failed |", "|---|---|---|---|---|"] + map(.row) | join("\n")),
       failures: (map(select(.ok | not) | "\(.label): \(.result)")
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

# BrowserStack gives no failure message, so a failed test points at its session instead.
# The classname matches xcpretty's, so simulator and device runs report the same Testmo tests.
junit() {
  jq -r --arg url "$1" '
    "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
    "<testsuites><testsuite name=\"RadarSDKE2EPermissionUITests\">",
    (.testcases.data[]? | .class as $class | .testcases[]?
      | @html "<testcase classname=\"RadarSDKE2EPermissionUITests.\($class)\" name=\"\(.name)\" time=\"\(.duration // 0)\">"
        + (if .status == "passed" then ""
           elif .status == "skipped" then "<skipped/>"
           else @html "<failure message=\"\(.status // "unknown") on BrowserStack\">\($url)</failure>" end)
        + "</testcase>"),
    "</testsuite></testsuites>"'
}

if [ -n "${JUNIT_DIR:-}" ]; then
  mkdir -p "$JUNIT_DIR"
  for session in $(jq -r '.devices[]?.sessions[]?.id' <<<"$STATUS"); do
    if ! SESSION=$(bs --fail --retry 5 --retry-all-errors --retry-delay 5 --max-time 30 "$API/builds/$BUILD_ID/sessions/$session"); then
      echo "::warning::BrowserStack session $session results are unavailable, so Testmo won't get them."
      continue
    fi
    junit "$DASHBOARD_URL/sessions/$session" <<<"$SESSION" >"$JUNIT_DIR/$(jq -r '"\(.device) (iOS \(.os_version))"' <<<"$SESSION").xml"
  done
fi

RESULT=$(report <<<"$STATUS")
REPORT=$(jq -r .report <<<"$RESULT")
echo "$REPORT"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then echo "$REPORT" >>"$GITHUB_STEP_SUMMARY"; fi

FAILED=$(jq -r '.failures[]' <<<"$RESULT")
if [ -n "$FAILED" ]; then
  while IFS= read -r line; do echo "::error::$line. See $DASHBOARD_URL"; done <<<"$FAILED"
  exit 1
fi
