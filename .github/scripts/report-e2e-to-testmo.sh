#!/usr/bin/env bash
# Reports E2E results to Testmo as one automation run in Native SDKs. `start` creates the run before the
# builds. `finish` adds one thread per JUnit file (one per BrowserStack device, one for the simulator),
# completes the run, timed by its longest thread rather than from `start`, which would count the builds and
# any BrowserStack queue wait, then links each test to the repository case in its @TestmoId annotation.
#
# Usage: report-e2e-to-testmo.sh start
#        report-e2e-to-testmo.sh finish <dir of JUnit files named "<device>.xml">
# Env:   TESTMO_TOKEN
#        start:  RUN_NAME, RUN_URL (the CI run, linked from the Testmo run). Writes run_id to GITHUB_OUTPUT.
#        finish: TESTMO_RUN_ID, BROWSERSTACK_URL (optional: the BrowserStack build, also linked)
set -euo pipefail

: "${TESTMO_TOKEN:?}"
INSTANCE=https://radar.testmo.net
PROJECT_ID=3 # Native SDKs
testmo() { npx --yes @testmo/testmo-cli@1.5.0 "$@"; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

case "${1:?Pass start or finish}" in
  start)
    : "${RUN_NAME:?}" "${RUN_URL:?}"
    testmo automation:resources:add-link --name "GitHub Actions" --url "$RUN_URL" --resources "$WORK/run.json"
    # create prints progress and the run ID on stdout; the ID is the last all-digit line.
    RUN_ID=$(testmo automation:run:create --instance "$INSTANCE" --project-id "$PROJECT_ID" \
      --name "$RUN_NAME" --source radar-sdk-ios-e2e --config "iOS SDK" --resources "$WORK/run.json" \
      | grep -E '^[0-9]+$' | tail -1)
    echo "Testmo run: $INSTANCE/automation/runs/view/$RUN_ID"
    if [ -n "${GITHUB_OUTPUT:-}" ]; then
      echo "run_id=$RUN_ID" >>"$GITHUB_OUTPUT"
    fi
    ;;
  finish)
    JUNIT_DIR=${2:?Pass the JUnit directory}
    RUN_ID=${TESTMO_RUN_ID:?}
    shopt -s nullglob # A job that failed before the tests has no JUnit files; the run still completes.
    # One rejected file must not drop the other lane's results or leave the run open, so fail at the end.
    failed=0
    for results in "$JUNIT_DIR"/*.xml; do
      device=$(basename "$results" .xml)
      if ! {
        testmo automation:resources:add-field --type string --name Device --value "$device" \
          --resources "$WORK/$device.json" &&
          testmo automation:run:submit-thread --instance "$INSTANCE" --run-id "$RUN_ID" \
            --thread-resources "$WORK/$device.json" --results "$results"
      }; then
        echo "::error::Testmo rejected the results for $device."
        failed=1
      fi
    done

    complete=(--instance "$INSTANCE" --run-id "$RUN_ID" --no-measure-elapsed)
    if [ -n "${BROWSERSTACK_URL:-}" ]; then
      testmo automation:resources:add-link --name "BrowserStack" --url "$BROWSERSTACK_URL" --resources "$WORK/complete.json"
      complete+=(--resources "$WORK/complete.json")
    fi
    testmo automation:run:complete "${complete[@]}"

    npx --yes @testmo/testmo-link@1.0.0 --instance "$INSTANCE" --project-id "$PROJECT_ID" \
      --run-id "$RUN_ID" --config .github/testmo-linking.yml

    echo "Testmo run: $INSTANCE/automation/runs/view/$RUN_ID"
    if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
      printf '\nTestmo run: [%s](%s/automation/runs/view/%s)\n' "$RUN_ID" "$INSTANCE" "$RUN_ID" >>"$GITHUB_STEP_SUMMARY"
    fi
    [ "$failed" = 0 ] || exit 1
    ;;
  *)
    echo "Pass start or finish" >&2
    exit 1
    ;;
esac
