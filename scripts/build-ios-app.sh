#!/bin/bash
# Builds the unsigned iOS Simulator app (Debug) and copies it to dist/ios/MarkdownCity.app.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="${MC_IOS_DERIVED_DATA:-/Volumes/SSD/DerivedData/markdown-city-ios}"
DEST="${MC_IOS_DESTINATION:-platform=iOS Simulator,name=iPhone 17}"
cd "$ROOT"
mkdir -p "$DERIVED"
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
