#!/usr/bin/env bash
set -euo pipefail

action="$1"
evidence="$RUNNER_TEMP/settings-v2-evidence/$EDITION"
derived="$RUNNER_TEMP/settings-v2-derived"
products="$derived/Build/Products"
mock_script=scripts/mock/mock_hub.py
mkdir -p "$evidence/shots"
export PERSONA_CONFIG="$RUNNER_TEMP/settings-v2-config.json"
export PERSONA_LEAN_DEV_BUILD=YES PERSONA_META_WEARABLES=NO
build=(xcodebuild -project apple/Persona.xcodeproj -scheme Persona -configuration Debug
  -derivedDataPath "$derived" -parallel-testing-enabled NO
  -clonedSourcePackagesDirPath "$RUNNER_TEMP/settings-v2-spm")
signing=(CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=)
settings=(GCC_GENERATE_DEBUGGING_SYMBOLS=NO COMPILER_INDEX_STORE_ENABLE=NO 'OTHER_SWIFT_FLAGS=$(inherited) -driver-batch-size-limit 100')

if [ "$action" = build ]; then
  export USE_COMPILER_WORKAROUNDS=0
  if [ "$EDITION" = before ]; then
    export USE_COMPILER_WORKAROUNDS=1
    mkdir -p "$RUNNER_TEMP/fixtures"
    cp "$mock_script" "$RUNNER_TEMP/fixtures/mock_hub.py"
    printf '%s\n' '{"app":{"bundle_id":"org.example.persona.settingsci","team_id":""}}' > "$PERSONA_CONFIG"
    cp .github/settings-v2-validation/SettingsV2Screenshots.swift apple/PersonaUITests/
    python3 scripts/persona_config.py xcconfig
    cp apple/Packages/PersonaSSH/Package.resolved "$RUNNER_TEMP/Package.resolved"
    python3 scripts/ci/apple_resolved.py --tracked apple/Packages/PersonaSSH/Package.resolved --staged "$RUNNER_TEMP/Package.resolved" --meta NO --evidence "$RUNNER_TEMP/resolved-variant.txt"
    cp "$RUNNER_TEMP/Package.resolved" apple/Packages/PersonaSSH/Package.resolved
    native/app-core/scripts/build-apple.sh --simulator
    xcrun simctl list runtimes -j > "$RUNNER_TEMP/runtimes.json"
    if ! python3 scripts/ci/apple_runtime.py "$RUNNER_TEMP/runtimes.json" --platform iOS --version 26.5 > "$RUNNER_TEMP/runtime-id"; then
      python3 scripts/ci/apple_runtime.py --platform iOS --version 26.5 --download
      xcrun simctl list runtimes -j > "$RUNNER_TEMP/runtimes.json"
      python3 scripts/ci/apple_runtime.py "$RUNNER_TEMP/runtimes.json" --platform iOS --version 26.5 > "$RUNNER_TEMP/runtime-id"
    fi
  else
    git -C "$GITHUB_WORKSPACE" fetch --no-tags --depth=1 origin "$FEATURE_REF"
    test "$(git -C "$GITHUB_WORKSPACE" rev-parse FETCH_HEAD)" = "$FEATURE"
    git -C "$GITHUB_WORKSPACE" diff --name-only -z "$BASELINE" "$FEATURE" \
      | git -C "$GITHUB_WORKSPACE" restore --source="$FEATURE" --worktree --pathspec-from-file=- --pathspec-file-nul
    cp "$RUNNER_TEMP/fixtures/mock_hub.py" "$mock_script"
  fi
  xcodegen dump --spec apple/project.yml --type json > "$RUNNER_TEMP/project.json"
  python3 .github/settings-v2-validation/prepare.py "$EDITION" "$RUNNER_TEMP/project.json" "$RUNNER_TEMP/SettingsV2.json"
  xcodegen generate --spec "$RUNNER_TEMP/SettingsV2.json" --project-root "$PWD/apple" --project "$PWD/apple"
  if [ "$EDITION" = before ]; then
    "${build[@]}" -resolvePackageDependencies
  fi
  "${build[@]}" -destination 'generic/platform=iOS Simulator' "ARCHS=$(uname -m)" \
    "${signing[@]}" "${settings[@]}" -showBuildTimingSummary build-for-testing > "$evidence/build.log" 2>&1 || {
    grep -nE 'error:|failed|BUILD FAILED' "$evidence/build.log" | tail -60
    exit 1
  }
  grep -E 'TEST BUILD SUCCEEDED|BUILD SUCCEEDED' "$evidence/build.log" | tail -8
  tar -cf "$RUNNER_TEMP/settings-v2-products-$EDITION.tar" -C "$derived/Build" Products
  exit 0
fi

test "$action" = test
xctestrun=$(find "$products" -maxdepth 1 -name '*.xctestrun' -print -quit)
test -s "$xctestrun"
export SIM_REUSE=0
sim=$(scripts/app/sim-boot.sh --profile stock --runtime "$(cat "$RUNNER_TEMP/runtime-id")" --device-type 'iPhone 17 Pro' "Persona Settings v2 $EDITION $GITHUB_RUN_ID")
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
xcrun simctl status_bar "$sim" override --time "9:41" || printf "%s\n" "Status bar override unavailable."
export SETTINGS_SIM="$sim" SETTINGS_SHOTS="$evidence/shots"
export TEST_RUNNER_PERSONA_MOCK_HUB=http://127.0.0.1:18772
export TEST_RUNNER_PERSONA_SETTINGS_V2_EDITION="$EDITION"
PORT=18772 MOCK_MODEL_PANEL_USAGE=1 python3 "$mock_script" > "$RUNNER_TEMP/settings-v2-mock-$EDITION.log" 2>&1 &
mock_pid=$!
curl --fail --silent -H "Authorization: Bearer mock" --retry 10 --retry-connrefused --max-time 3 "$TEST_RUNNER_PERSONA_MOCK_HUB/api/v1/assistant" | python3 -c 'import json,sys; assert json.load(sys.stdin)["settings_v2"]'

run_tests() {
  local name="$1" result status=0
  shift
  result="$RUNNER_TEMP/settings-v2-$EDITION-$name.xcresult"
  xcodebuild -xctestrun "$xctestrun" -destination "platform=iOS Simulator,id=$sim" \
    -destination-timeout 120 -parallel-testing-enabled NO -resultBundlePath "$result" \
    "$@" test-without-building > "$evidence/$name.log" 2>&1 || status=$?
  grep -nE 'error:|Test .*passed|Test .*failed|Executed|TEST (SUCCEEDED|FAILED)' "$evidence/$name.log" | tail -85 || true
  xcrun xcresulttool get test-results summary --path "$result" > "$evidence/$name.json" || true
  return "$status"
}

unit_status=0
ui_status=0
if [ "$EDITION" = after ]; then
  run_tests units \
    -only-testing:PersonaTests/SettingsV2RegistryTests \
    -only-testing:PersonaTests/SettingsV2RepositoriesSkillsPresentationTests \
    -only-testing:PersonaTests/SettingsNavigationTests \
    -only-testing:PersonaTests/SettingsRegistryTests \
    -only-testing:PersonaTests/WebPublishingUITests \
    -only-testing:PersonaTests/LabsSettingsTests \
    -only-testing:PersonaTests/TokenRatchetTests || unit_status=$?
fi
run_tests ui -only-testing:PersonaUITests/SettingsV2Screenshots || ui_status=$?
printf 'UI status %d, unit status %d.\n' "$ui_status" "$unit_status"
test "$unit_status" = 0
test "$ui_status" = 0
test "$(find "$evidence/shots" -name '*.png' | wc -l | tr -d ' ')" = 8
