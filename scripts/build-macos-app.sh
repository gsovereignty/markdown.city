#!/bin/bash
# Builds MarkdownCity release binary and packages a launchable, ad-hoc signed .app bundle.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
if [ -n "${MC_MACOS_SCRATCH:-}" ]; then
  SCRATCH="$MC_MACOS_SCRATCH"
elif [ -d "/Volumes/SSD/DerivedData" ]; then
  SCRATCH="/Volumes/SSD/DerivedData/markdown-city-macos"
else
  SCRATCH="${RUNNER_TEMP:-${TMPDIR:-/tmp}}/markdown-city-macos"
fi
mkdir -p "$SCRATCH"
export MC_GIT_COMMIT="${MC_GIT_COMMIT:-$(git rev-parse HEAD 2>/dev/null || echo unknown)}"
swift build -c release --package-path macos --scratch-path "$SCRATCH" --product MarkdownCity
BIN="$SCRATCH/release/MarkdownCity"
APP="$ROOT/dist/macos/MarkdownCity.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/MarkdownCity"
cp "$ROOT/macos/Resources/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>MarkdownCity</string>
  <key>CFBundleDisplayName</key><string>Markdown City</string>
  <key>CFBundleIdentifier</key><string>city.markdown.MarkdownCity</string>
  <key>CFBundleExecutable</key><string>MarkdownCity</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSCameraUsageDescription</key><string>Markdown City uses the camera to scan a pairing QR code from your other device. The camera is only used for QR scanning.</string>
</dict>
</plist>
PLIST
codesign --force --sign - --timestamp=none "$APP"
codesign --verify --deep --strict --verbose=2 "$APP"
echo "Built: $APP"
ls -la "$APP/Contents/MacOS"
