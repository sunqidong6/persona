#!/usr/bin/env bash
set -euo pipefail

source scripts/ci/common.sh
evidence="$RUNNER_TEMP/settings-v2-after-evidence"
derived="$RUNNER_TEMP/settings-v2-derived"
products="$derived/Build/Products"
mkdir -p "$evidence"
export PERSONA_CONFIG="$RUNNER_TEMP/settings-v2-config.json"
export PERSONA_LEAN_DEV_BUILD=YES PERSONA_META_WEARABLES=NO
build=(xcodebuild -project apple/Persona.xcodeproj -scheme Persona -configuration Debug
  -derivedDataPath "$derived" -parallel-testing-enabled NO
  -clonedSourcePackagesDirPath "$RUNNER_TEMP/settings-v2-spm")
signing=(CODE_SIGNING_ALLOWED=YES CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=)
settings=(GCC_GENERATE_DEBUGGING_SYMBOLS=NO COMPILER_INDEX_STORE_ENABLE=NO 'OTHER_SWIFT_FLAGS=$(inherited) -driver-batch-size-limit 100')

build_target() {
  local mode="$1" log_name="$2"
  "${build[@]}" -destination 'generic/platform=iOS Simulator' "ARCHS=$(uname -m)" \
    "${signing[@]}" "${settings[@]}" -showBuildTimingSummary "$mode" > "$evidence/$log_name.log" 2>&1 || {
    grep -nE 'error:|failed|BUILD FAILED' "$evidence/$log_name.log" | tail -70
    exit 1
  }
  grep -E 'TEST BUILD SUCCEEDED|BUILD SUCCEEDED' "$evidence/$log_name.log" | tail -8
}

if [ "$1" = app ]; then
  printf '%s\n' '{"app":{"bundle_id":"org.example.persona.settingsci","team_id":""}}' > "$PERSONA_CONFIG"
  python3 scripts/persona_config.py xcconfig
  cp apple/Packages/PersonaSSH/Package.resolved "$RUNNER_TEMP/Package.resolved"
  python3 scripts/ci/apple_resolved.py --tracked apple/Packages/PersonaSSH/Package.resolved --staged "$RUNNER_TEMP/Package.resolved" --meta NO --evidence "$RUNNER_TEMP/resolved-variant.txt"
  cp "$RUNNER_TEMP/Package.resolved" apple/Packages/PersonaSSH/Package.resolved
  native/app-core/scripts/build-apple.sh --simulator
  xcodegen dump --spec apple/project.yml --type json > "$RUNNER_TEMP/project.json"
  USE_COMPILER_WORKAROUNDS=1 python3 .github/settings-v2-validation/prepare.py after "$RUNNER_TEMP/project.json" "$RUNNER_TEMP/SettingsV2.json"
  xcodegen generate --spec "$RUNNER_TEMP/SettingsV2.json" --project-root "$PWD/apple" --project "$PWD/apple"
  "${build[@]}" -resolvePackageDependencies
  build_target build app-build
  tar -cf "$RUNNER_TEMP/settings-v2-products-after.tar" -C "$derived/Build" Products/Debug-iphonesimulator/Persona.app
  exit 0
fi

if [ "$1" = suite ]; then
  build_target build-for-testing test-build
  exit 0
fi

test "$1" = test
xctestrun=$(find "$products" -maxdepth 1 -name '*.xctestrun' -print -quit)
test -s "$xctestrun"
xcrun simctl list runtimes -j > "$RUNNER_TEMP/settings-v2-runtimes.json"
runtime=$(python3 scripts/ci/apple_runtime.py "$RUNNER_TEMP/settings-v2-runtimes.json" --platform iOS --version 26.5)
export SIM_REUSE=0 SIM_BOOT_TIMEOUT=600
sim=$(scripts/app/sim-boot.sh --profile stock --runtime "$runtime" --device-type 'iPhone 17 Pro' "Persona Settings tests $GITHUB_RUN_ID")
cleanup() {
  xcrun simctl shutdown "$sim" || true
  xcrun simctl delete "$sim" || true
}
trap cleanup EXIT
result="$RUNNER_TEMP/settings-v2-units.xcresult"
status=0
ci_run 'Run the Settings suites' 1500 \
  xcodebuild -xctestrun "$xctestrun" -destination "platform=iOS Simulator,id=$sim" \
  -destination-timeout 120 -parallel-testing-enabled NO -test-timeouts-enabled YES \
  -testLanguage zh-Hans -testRegion CN -resultBundlePath "$result" \
  -only-testing:PersonaTests/SettingsV2RegistryTests \
  -only-testing:PersonaTests/SettingsV2RepositoriesSkillsPresentationTests \
  -only-testing:PersonaTests/SettingsNavigationTests \
  -only-testing:PersonaTests/SettingsRegistryTests \
  -only-testing:PersonaTests/WebPublishingUITests \
  -only-testing:PersonaTests/LabsSettingsTests \
  -only-testing:PersonaTests/TokenRatchetTests \
  test-without-building | tee "$evidence/units.log" || status=$?
xcrun xcresulttool get test-results summary --path "$result" > "$evidence/units.json" || true
test "$status" = 0
