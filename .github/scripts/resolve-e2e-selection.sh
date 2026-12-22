#!/usr/bin/env bash
# Resolves which iOS devices and tests an E2E run covers from the workflow's inputs.
#
# Usage: resolve-e2e-selection.sh                   resolve the selection
#        resolve-e2e-selection.sh default-devices   print every supported device as a JSON array
# Env:   SCHEDULE (optional): github.event.schedule, the cron that fired.
#        PRESET_SCHEDULE: the preset nightly's cron, which e2e.yml aliases from its on.schedule entry.
#        INPUTS (optional): toJSON(inputs). Unset, "", "null" and "{}" select every device and the whole suite.
#        GITHUB_EVENT_NAME, GITHUB_OUTPUT, GITHUB_STEP_SUMMARY (set by Actions)
# The event picks the runner ("both", "browserstack" or "simulator") and tracking_options ("custom" or "preset"):
#        workflow_dispatch  the runner and tracking_options inputs, defaulting to both and custom
#        schedule           both lanes; preset when SCHEDULE is PRESET_SCHEDULE, else custom
#        any other event    the simulator lane only, custom
#        The simulator covers iOS 26 only: "both" skips it when iOS 26 isn't selected, and "simulator" fails
#        unless every iOS version or only iOS 26 is.
# Inputs: ios_<N> booleans pick the iOS versions (none present means all of them).
#        tests: comma-separated class or class/test ids; empty means the whole suite.
# Writes devices, only_testing (Class/test ids, [] for the whole suite), partial, simulator (true when the
# simulator lane runs), runner and tracking_options to GITHUB_OUTPUT. A preset run adds a
# "Tracking options: preset" line to the Selection summary.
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

fail() {
  echo "::error::$1"
  exit 1
}

# PRESET_SCHEDULE is required, so a broken alias fails every run instead of turning the preset nightly custom.
: "${GITHUB_EVENT_NAME:?}" "${PRESET_SCHEDULE:?}" "${GITHUB_OUTPUT:?}" "${GITHUB_STEP_SUMMARY:?}"

# shortcut: sees only direct "[final] class X: RadarE2EPermissionUITestCase" subclasses, their extensions and their
# one-line "[attributes] func test…" (types end at a column-0 "}"); any other *Tests type fails, upgrade if tests move.
IDS=$(awk '
  FNR == 1 || /^\}/ { type = "" }
  /^[A-Za-z@]/ {
    for (i = 1; i < NF; i++) if ($i ~ /^(class|struct|enum|actor|extension)$/) {
      type = $(i + 1); sub(/[:<{].*/, "", type); break
    }
  }
  /^[ \t]*(final )?class [A-Za-z0-9_]+: RadarE2EPermissionUITestCase[ \t]*\{/ {
    type = $0; sub(/^[ \t]*(final )?class /, "", type); sub(/:.*/, "", type); scanned[type] = 1; next
  }
  /^[ \t]*((@[A-Za-z]+(\([^)]*\))?|override|final|public|internal|open|nonisolated)[ \t]+)*func test[A-Za-z0-9_]*\(/ {
    match($0, /func test[A-Za-z0-9_]*\(/)
    n++; owner[n] = type; name[n] = substr($0, RSTART + 5, RLENGTH - 6); file[n] = FILENAME; sub(/.*\//, "", file[n])
  }
  END {
    for (i = 1; i <= n; i++) {
      if (owner[i] in scanned) print owner[i] "/" name[i]
      else if (owner[i] ~ /Tests$/) {
        print "::error::" file[i] ": " owner[i] "/" name[i] " is not in a direct RadarE2EPermissionUITestCase subclass" \
          " or its extension, so the resolver cannot attribute it" > "/dev/stderr"
        failed = 1
      }
    }
    exit failed
  }
' "$(dirname "$0")"/../../RadarSDKE2ETests/XCUITestWrapper/*.swift)

# One value only, so a stray second one can't slip past the checks below.
IN=$(jq -sc 'if length == 1 then .[0] // {} else error("INPUTS must be one JSON value") end' <<<"${INPUTS:-null}")

# A missing or empty dispatch input takes its default.
case "$GITHUB_EVENT_NAME" in
  workflow_dispatch)
    RUNNER=$(jq -r '(.runner // "") | if . == "" then "both" else . end' <<<"$IN")
    TRACKING=$(jq -r '(.tracking_options // "") | if . == "" then "custom" else . end' <<<"$IN")
    ;;
  schedule)
    RUNNER=both
    if [ "${SCHEDULE:-}" = "$PRESET_SCHEDULE" ]; then TRACKING=preset; else TRACKING=custom; fi
    ;;
  *)
    RUNNER=simulator
    TRACKING=custom
    ;;
esac
case "$RUNNER" in
  both | browserstack | simulator) ;;
  *) fail "runner must be both, browserstack or simulator." ;;
esac
case "$TRACKING" in
  custom | preset) ;;
  *) fail "tracking_options must be custom or preset." ;;
esac

NL=$'\n'
majors() { sed 's/.*-//'; }
ALL=$(jq -r '.[]' <<<"$DEVICES")
MAJORS=$(majors <<<"$ALL")
SUPPORTED=${MAJORS//$NL/, }

# One "ios_<N> true|false" line per box; only the JSON boolean true counts.
BOXES=$(jq -r 'to_entries[] | select(.key | test("\\Aios_[0-9]+\\z")) | "\(.key) \(.value == true)"' <<<"$IN")
SELECTED=$ALL
if [ -n "$BOXES" ]; then
  while IFS=' ' read -r box _; do
    grep -qx "${box#ios_}" <<<"$MAJORS" || fail "Unsupported iOS version. Supported: $SUPPORTED"
  done <<<"$BOXES"
  SELECTED=$(while IFS= read -r device; do
    if grep -qx "ios_${device##*-} true" <<<"$BOXES"; then echo "$device"; fi
  done <<<"$ALL")
  [ -n "$SELECTED" ] || fail "Pick at least one iOS version"
fi
if [ "$RUNNER" = simulator ] && [ "$SELECTED" != "$ALL" ] && [ "$(majors <<<"$SELECTED")" != 26 ]; then
  fail "The simulator runs iOS 26 only. Tick every iOS version, or only iOS 26."
fi

# printf -v rather than $(...), which would also strip a trailing newline
trim() {
  local s=$1
  s=${s#"${s%%[![:blank:]]*}"}
  printf -v "$2" %s "${s%"${s##*[![:blank:]]}"}"
}

ID_FORMAT='^[A-Za-z0-9_]+(/[A-Za-z0-9_]+)?$'
# The x keeps $(...) from trimming a trailing newline. bash drops a NUL, so jq swaps it for a character
# the format check rejects.
RAW=$(jq -j '((.tests // "") | gsub("\u0000"; "\u0001")) + "x"' <<<"$IN")
RAW=${RAW%x}
TESTS=
while IFS= read -r -d ',' entry; do
  trim "$entry" entry
  [ -n "$entry" ] || continue
  entry=${entry#RadarSDKE2EPermissionUITests/}
  [[ $entry =~ $ID_FORMAT ]] || fail "Each tests entry must be a class or class/test name of letters, digits and underscores."
  if ! grep -Fqx "$entry" <<<"$TESTS"; then
    TESTS+="$entry$NL"
  fi
done <<<"$RAW,"
[ -z "$RAW" ] || [ -n "$TESTS" ] || fail "tests has no class or class/test ids. Leave it empty to run the whole suite."

# Every entry passed the format check, so it is safe in a pattern.
ONLY=
while IFS= read -r entry; do
  [ -n "$entry" ] || continue
  MATCHES=$(grep -E "^$entry(/|\$)" <<<"$IDS" || true)
  [ -n "$MATCHES" ] || fail "Unknown test id $entry"
  ONLY+="$MATCHES$NL"
done <<<"$TESTS"

PARTIAL=false
if [ "$SELECTED" != "$ALL" ] || [ -n "$TESTS" ]; then PARTIAL=true; fi
SIMULATOR=false
if [ "$RUNNER" != browserstack ] && grep -qx 26 <<<"$(majors <<<"$SELECTED")"; then SIMULATOR=true; fi

json_array() { jq -Rnc '[inputs | select(. != "")]'; }
SELECTED_JSON=$(json_array <<<"$SELECTED")
ONLY_JSON=$(awk '!($0 in seen) { seen[$0] = 1; print }' <<<"$ONLY" | json_array)
{
  echo "devices=$SELECTED_JSON"
  echo "only_testing=$ONLY_JSON"
  echo "partial=$PARTIAL"
  echo "simulator=$SIMULATOR"
  echo "runner=$RUNNER"
  echo "tracking_options=$TRACKING"
} >>"$GITHUB_OUTPUT"

{
  printf '\n## Selection\n\n| iOS | Device |\n|---|---|\n'
  if [ "$RUNNER" != simulator ]; then
    while IFS= read -r device; do echo "| ${device##*-} | ${device%-*} |"; done <<<"$SELECTED"
  fi
  if [ "$SIMULATOR" = true ]; then echo '| 26.2 | Simulator |'; fi
  echo
  if [ -z "$TESTS" ]; then
    echo '- Whole suite'
  else
    while IFS= read -r entry; do
      [ -n "$entry" ] || continue
      echo "- $entry"
    done <<<"$TESTS"
  fi
  echo
  if [ "$TRACKING" = preset ]; then
    echo 'Tracking options: preset'
    echo
  fi
} >>"$GITHUB_STEP_SUMMARY"
