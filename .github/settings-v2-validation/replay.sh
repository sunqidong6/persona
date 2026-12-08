#!/usr/bin/env bash
set -euo pipefail

source scripts/ci/common.sh
evidence="$RUNNER_TEMP/settings-v2-replay"
products="$RUNNER_TEMP/settings-v2-replay-products"
capture="$RUNNER_TEMP/settings-v2-capture"
mkdir -p "$evidence/shots" "$products" "$capture"
tar -xf "$RUNNER_TEMP/settings-v2-products/settings-v2-products-$EDITION.tar" \
  -C "$products" Products/Debug-iphonesimulator/Persona.app
cp -R .github/settings-v2-validation/capture/. "$capture/"
xcodegen generate --spec "$capture/project.yml" --project "$capture"
python3 .github/settings-v2-validation/prepare-mock.py
xcrun simctl list runtimes -j > "$RUNNER_TEMP/settings-v2-runtimes.json"
runtime=$(python3 scripts/ci/apple_runtime.py "$RUNNER_TEMP/settings-v2-runtimes.json" --platform iOS --version 26.5)
export SIM_REUSE=0
sim=$(scripts/app/sim-boot.sh --profile stock --runtime "$runtime" --device-type 'iPhone 17 Pro' "Persona Settings v2 replay $GITHUB_RUN_ID" 2> >(tee "$evidence/boot.log" >&2))
mock_pid=
cleanup() {
  if [ -n "$mock_pid" ]; then
    kill "$mock_pid" 2>/dev/null || true
    wait "$mock_pid" 2>/dev/null || true
  fi
  xcrun simctl shutdown "$sim" || true
  xcrun simctl delete "$sim" || true
}
trap cleanup EXIT
xcrun simctl status_bar "$sim" override --time "9:41" || printf '%s\n' 'Status bar override unavailable.'
ci_run 'Install the previously built Persona app' 120 \
  xcrun simctl install "$sim" "$products/Products/Debug-iphonesimulator/Persona.app"

export SETTINGS_SIM="$sim" SETTINGS_SHOTS="$evidence/shots"
export TEST_RUNNER_PERSONA_SETTINGS_V2_EDITION="$EDITION"
PORT=18772 MOCK_MODEL_PANEL_USAGE=1 python3 scripts/mock/mock_hub.py > "$evidence/mock.log" 2>&1 &
mock_pid=$!
curl --fail --silent -H 'Authorization: Bearer mock' --retry 10 --retry-connrefused \
  --max-time 3 http://127.0.0.1:18772/api/v1/assistant \
  | python3 -c 'import json,sys; assert json.load(sys.stdin)["settings_v2"]'

result="$RUNNER_TEMP/settings-v2-replay.xcresult"
status=0
ci_run 'Capture the Settings screens in both appearances' 1450 \
  xcodebuild -project "$capture/SettingsCapture.xcodeproj" -scheme CaptureHost -configuration Debug \
  -derivedDataPath "$RUNNER_TEMP/settings-v2-capture-derived" -destination "platform=iOS Simulator,id=$sim" \
  CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual \
  GCC_GENERATE_DEBUGGING_SYMBOLS=NO COMPILER_INDEX_STORE_ENABLE=NO \
  -destination-timeout 120 -parallel-testing-enabled NO -test-timeouts-enabled YES \
  -default-test-execution-time-allowance 360 -maximum-test-execution-time-allowance 420 \
  -resultBundlePath "$result" test | tee "$evidence/ui.log" || status=$?
xcrun xcresulttool get test-results summary --path "$result" > "$evidence/ui.json" || true
test "$status" = 0
expected=4
if [ "$EDITION" = after ]; then expected=8; fi
test "$(find "$evidence/shots" -name '*.png' | wc -l | tr -d ' ')" = "$expected"
