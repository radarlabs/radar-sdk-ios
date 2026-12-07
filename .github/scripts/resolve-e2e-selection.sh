#!/usr/bin/env bash
# Resolves which iOS devices and tests an E2E run covers from the workflow's inputs. It fails on a
# bad selection before anything is built, then writes the result to the step outputs and job summary.
#
# Usage: resolve-e2e-selection.sh                   resolve the selection
#        resolve-e2e-selection.sh default-devices   print every supported device as a JSON array
# Env:   INPUTS (optional): toJSON(inputs). Unset, "", "null" and "{}" select every device and the whole suite.
#        RUNNER: "simulator", or anything else for BrowserStack
#        GITHUB_OUTPUT, GITHUB_STEP_SUMMARY (set by Actions)
# Inputs: ios_<N> booleans pick the iOS versions (none present means all of them).
#        tests: comma-separated class or class/test ids; empty means the whole suite.
# Writes devices, only_testing (bare ids, [] for the whole suite) and partial to GITHUB_OUTPUT.
set -euo pipefail

# Each device name ends in its iOS major version.
DEVICES='["iPhone 13-15","iPhone 14-16","iPhone 15-17","iPhone 16-18","iPhone 17 Pro-26","iPhone 18 Pro-27"]'

if [ $# -gt 0 ]; then
  if [ "$1" != default-devices ]; then
    echo "Usage: resolve-e2e-selection.sh [default-devices]" >&2
    exit 1
  fi
  echo "$DEVICES"
  exit 0
fi

: "${RUNNER:?}" "${GITHUB_OUTPUT:?}" "${GITHUB_STEP_SUMMARY:?}"

# shortcut: sees only direct "final class X: RadarE2EPermissionUITestCase" subclasses and their "func test…", upgrade if tests move.
IDS=$(awk '
  FNR == 1 { class = "" }
  /^[ \t]*final class [A-Za-z0-9_]+: RadarE2EPermissionUITestCase[ \t]*\{/ { class = $3; sub(/:$/, "", class); print class; next }
  class != "" && /^[ \t]*func test[A-Za-z0-9_]*\(/ { name = $2; sub(/\(.*/, "", name); print class "/" name }
' "$(dirname "$0")"/../../RadarSDKE2ETests/XCUITestWrapper/*.swift | jq -Rnc '[inputs]')

RESULT=$(jq -c --argjson devices "$DEVICES" --argjson ids "$IDS" --arg runner "$RUNNER" '
  def major: capture("-(?<n>[0-9]+)$").n;
  (. // {}) as $in
  | [$in | keys[] | select(test("\\Aios_[0-9]+\\z"))] as $boxes
  | [$boxes[] | ltrimstr("ios_")] as $asked
  | [$boxes[] | select($in[.] == true) | ltrimstr("ios_")] as $ticked
  | ($devices | map(major)) as $majors
  | (if $boxes == [] then $devices else [$devices[] | select(major | IN($ticked[]))] end) as $selected
  | [($in.tests // "") | split(",")[] | gsub("^[ \t]+|[ \t]+$"; "") | select(. != "")
     | ltrimstr("RadarSDKE2EPermissionUITests/")] as $entries
  | (reduce $entries[] as $id ([]; if IN(.[]; $id) then . else . + [$id] end)) as $tests
  | ($entries | map(select(IN($ids[]) | not)) | first) as $unknown
  | if ($asked | any(IN($majors[]) | not)) then
      {error: "Unsupported iOS version. Supported: \($majors | join(", "))"}
    elif $boxes != [] and $ticked == [] then
      {error: "Pick at least one iOS version"}
    elif $runner == "simulator" and ($selected | length) != ($devices | length) and ($selected | map(major)) != ["26"] then
      {error: "The simulator runs iOS 26 only. Tick every iOS version, or only iOS 26."}
    elif any($entries[]; test("\\A[A-Za-z0-9_]+(/[A-Za-z0-9_]+)?\\z") | not) then
      {error: "Each tests entry must be a class or class/test name of letters, digits and underscores."}
    elif $unknown != null then
      {error: "Unknown test id \($unknown)"}
    else
      {devices: $selected, only_testing: $tests, partial: (($selected | length) < ($devices | length) or ($tests | length) > 0)}
    end' <<<"${INPUTS:-null}")

if ERROR=$(jq -er .error <<<"$RESULT"); then
  echo "::error::$ERROR"
  exit 1
fi

jq -r '"devices=\(.devices | tojson)", "only_testing=\(.only_testing | tojson)", "partial=\(.partial)"' \
  <<<"$RESULT" >>"$GITHUB_OUTPUT"

jq -r --arg runner "$RUNNER" '
  "", "## Selection", "", "| iOS | Device |", "|---|---|",
  (if $runner == "simulator" then "| 26.2 | Simulator |"
   else .devices[] | capture("^(?<name>.*)-(?<n>[0-9]+)$") | "| \(.n) | \(.name) |" end),
  "",
  (if .only_testing == [] then "- Whole suite" else .only_testing[] | "- \(.)" end),
  ""' <<<"$RESULT" >>"$GITHUB_STEP_SUMMARY"
