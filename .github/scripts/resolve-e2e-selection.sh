#!/usr/bin/env bash
# Resolves which iOS devices and tests an E2E run covers from the workflow's inputs.
#
# Usage: resolve-e2e-selection.sh                   resolve the selection
#        resolve-e2e-selection.sh default-devices   print every supported device as a JSON array
# Env:   INPUTS (optional): toJSON(inputs). Unset, "", "null" and "{}" select every device and the whole suite.
#        RUNNER: "simulator", or anything else for BrowserStack
#        GITHUB_OUTPUT, GITHUB_STEP_SUMMARY (set by Actions)
# Inputs: ios_<N> booleans pick the iOS versions (none present means all of them).
#        tests: comma-separated class or class/test ids; empty means the whole suite.
# Writes devices, only_testing (Class/test ids, [] for the whole suite) and partial to GITHUB_OUTPUT.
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

# shortcut: sees only direct "[final] class X: RadarE2EPermissionUITestCase" subclasses, each closed by a
# column-0 "}", and their "func test…", upgrade if tests move.
IDS=$(awk '
  FNR == 1 || /^\}/ { class = "" }
  /^[ \t]*(final )?class [A-Za-z0-9_]+: RadarE2EPermissionUITestCase[ \t]*\{/ {
    class = $0; sub(/^[ \t]*(final )?class /, "", class); sub(/:.*/, "", class); next
  }
  class != "" && /^[ \t]*func test[A-Za-z0-9_]*\(/ { name = $2; sub(/\(.*/, "", name); print class "/" name }
' "$(dirname "$0")"/../../RadarSDKE2ETests/XCUITestWrapper/*.swift)

RESULT=$(jq -sc --argjson devices "$DEVICES" --arg ids "$IDS" --arg runner "$RUNNER" '
  def major: capture("-(?<n>[0-9]+)$").n;
  def uniq: reduce .[] as $x ([]; if IN(.[]; $x) then . else . + [$x] end);
  def under($t): . == $t or startswith($t + "/");
  (if length == 1 then .[0] else error("INPUTS must be one JSON value") end // {}) as $in
  | [$in | keys[] | select(test("\\Aios_[0-9]+\\z"))] as $boxes
  | ($devices | map(major)) as $majors
  | [$devices[] | select($boxes == [] or $in["ios_" + major] == true)] as $selected
  | ($in.tests // "") as $raw
  | ([$raw | split(",")[] | gsub("^[ \t]+|[ \t]+$"; "") | select(. != "")
      | ltrimstr("RadarSDKE2EPermissionUITests/")] | uniq) as $tests
  | ($ids | split("\n")) as $known
  | (first($tests[] | select(. as $t | any($known[]; under($t)) | not)) // null) as $unknown
  | if any($boxes[]; ltrimstr("ios_") | IN($majors[]) | not) then
      {error: "Unsupported iOS version. Supported: \($majors | join(", "))"}
    elif $selected == [] then
      {error: "Pick at least one iOS version"}
    elif $runner == "simulator" and $selected != $devices and ($selected | map(major)) != ["26"] then
      {error: "The simulator runs iOS 26 only. Tick every iOS version, or only iOS 26."}
    elif $raw != "" and $tests == [] then
      {error: "tests has no class or class/test ids. Leave it empty to run the whole suite."}
    elif any($tests[]; test("\\A[A-Za-z0-9_]+(/[A-Za-z0-9_]+)?\\z") | not) then
      {error: "Each tests entry must be a class or class/test name of letters, digits and underscores."}
    elif $unknown != null then
      {error: "Unknown test id \($unknown)"}
    else
      {devices: $selected, tests: $tests, partial: ($selected != $devices or $tests != []),
       only_testing: ([$tests[] as $t | $known[] | select(under($t))] | uniq)}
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
  (if .tests == [] then "- Whole suite" else .tests[] | "- \(.)" end),
  ""' <<<"$RESULT" >>"$GITHUB_STEP_SUMMARY"
