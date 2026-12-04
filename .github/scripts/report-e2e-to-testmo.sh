#!/usr/bin/env bash
# Reports E2E results to Testmo as one automation run in Native SDKs, with one thread per JUnit
# file (one per device), then links each test to the repository case in its @TestmoId annotation.
#
# Usage: report-e2e-to-testmo.sh <dir of JUnit files named "<device>.xml">
# Env:   TESTMO_TOKEN, RUN_NAME, RUN_URL (the CI run, linked from the Testmo run)
#        BROWSERSTACK_URL (optional): the BrowserStack build, also linked from the Testmo run
set -euo pipefail

JUNIT_DIR=${1:?Pass the JUnit directory}
: "${TESTMO_TOKEN:?}" "${RUN_NAME:?}" "${RUN_URL:?}"

INSTANCE=https://radar.testmo.net
PROJECT_ID=3 # Native SDKs
testmo() { npx --yes @testmo/testmo-cli@1.5.0 "$@"; }

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

testmo automation:resources:add-link --name "GitHub Actions" --url "$RUN_URL" --resources "$WORK/run.json"
if [ -n "${BROWSERSTACK_URL:-}" ]; then
  testmo automation:resources:add-link --name "BrowserStack" --url "$BROWSERSTACK_URL" --resources "$WORK/run.json"
fi

# create prints progress and the run ID on stdout; the ID is the last all-digit line.
RUN_ID=$(testmo automation:run:create --instance "$INSTANCE" --project-id "$PROJECT_ID" \
  --name "$RUN_NAME" --source radar-sdk-ios-e2e --config "iOS SDK" --resources "$WORK/run.json" \
  | grep -E '^[0-9]+$' | tail -1)

for results in "$JUNIT_DIR"/*.xml; do
  device=$(basename "$results" .xml)
  testmo automation:resources:add-field --type string --name Device --value "$device" \
    --resources "$WORK/$device.json"
  testmo automation:run:submit-thread --instance "$INSTANCE" --run-id "$RUN_ID" \
    --thread-resources "$WORK/$device.json" --results "$results"
done

# Results are submitted after the tests finish, so time the run by its longest thread, not by this script.
testmo automation:run:complete --instance "$INSTANCE" --run-id "$RUN_ID" --no-measure-elapsed

npx --yes @testmo/testmo-link@1.0.0 --instance "$INSTANCE" --project-id "$PROJECT_ID" \
  --run-id "$RUN_ID" --config .github/testmo-linking.yml

echo "Testmo run: $INSTANCE/automation/runs/view/$RUN_ID"
if [ -n "${GITHUB_STEP_SUMMARY:-}" ]; then
  printf '\nTestmo run: [%s](%s/automation/runs/view/%s)\n' "$RUN_ID" "$INSTANCE" "$RUN_ID" >>"$GITHUB_STEP_SUMMARY"
fi
