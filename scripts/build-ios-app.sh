#!/bin/bash
# Builds the unsigned iOS Simulator app (Debug) and copies it to dist/ios/MarkdownCity.app.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ -n "${MC_IOS_DERIVED_DATA:-}" ]; then
  DERIVED="$MC_IOS_DERIVED_DATA"
elif [ -d "/Volumes/SSD/DerivedData" ]; then
  DERIVED="/Volumes/SSD/DerivedData/markdown-city-ios"
else
  DERIVED="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/markdown-city-ios"
fi
DEST="${MC_IOS_DESTINATION:-platform=iOS Simulator,name=iPhone 17}"
cd "$ROOT"
mkdir -p "$DERIVED"
export MC_GIT_COMMIT="${MC_GIT_COMMIT:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}"
set -o pipefail
xcodebuild \
  -project ios/MarkdownCity.xcodeproj \
  -scheme MarkdownCity \
  -configuration Debug \
  -destination "$DEST" \
  -derivedDataPath "$DERIVED" \
  CODE_SIGNING_ALLOWED=NO \
  build 2>&1 | tail -40
APP="$DERIVED/Build/Products/Debug-iphonesimulator/MarkdownCity.app"
DIST="$ROOT/dist/ios/MarkdownCity.app"
rm -rf "$DIST"
mkdir -p "$ROOT/dist/ios"
cp -R "$APP" "$DIST"
echo "Built: $DIST"
ls -la "$DIST" | head -20
