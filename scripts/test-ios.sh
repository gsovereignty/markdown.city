#!/bin/bash
# Runs MarkdownCity tests on the iOS Simulator:
#   1. shared core tests from the multiplatform Swift package (MarkdownCity-Package)
#   2. app-project unit tests (shared test suite compiled in the iOS project)
#   3. simulator app artifact build (scripts/build-ios-app.sh)
#   4. optional XCUITest flows when RUN_UI_TESTS=1
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ -n "${MC_IOS_DERIVED_DATA:-}" ]; then
  DERIVED="$MC_IOS_DERIVED_DATA"
elif [ -d "/Volumes/SSD/DerivedData" ]; then
  DERIVED="/Volumes/SSD/DerivedData/markdown-city-ios"
else
  DERIVED="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/markdown-city-ios"
fi
# Package-scheme tests build the CLI executable named MarkdownCity; keep them out of the
# app project's DerivedData so TEST_TARGET_NAME never resolves to the package product.
PACKAGE_DERIVED="${DERIVED}-package"
DEST="${MC_IOS_DESTINATION:-platform=iOS Simulator,name=iPhone 17}"
RUN_UI="${RUN_UI_TESTS:-0}"
export MC_GIT_COMMIT="${MC_GIT_COMMIT:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}"
set -o pipefail

echo "==> Shared core tests on iOS Simulator (package scheme)"
(cd "$ROOT/macos" && xcodebuild test -scheme MarkdownCity-Package -destination "$DEST" -derivedDataPath "$PACKAGE_DERIVED" 2>&1 | tail -40)

echo "==> iOS app-project unit tests"
xcodebuild test -project "$ROOT/ios/MarkdownCity.xcodeproj" -scheme MarkdownCity -destination "$DEST" -derivedDataPath "$DERIVED" -only-testing:MarkdownCityTests 2>&1 | tail -40

echo "==> Build simulator app artifact"
"$ROOT/scripts/build-ios-app.sh"

if [ "$RUN_UI" = "1" ]; then
  echo "==> XCUITest flows"
  xcodebuild test -project "$ROOT/ios/MarkdownCity.xcodeproj" -scheme MarkdownCity -destination "$DEST" -derivedDataPath "$DERIVED" -only-testing:MarkdownCityUITests 2>&1 | tail -60
fi

echo "iOS tests done"
