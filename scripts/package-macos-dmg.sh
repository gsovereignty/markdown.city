#!/bin/bash
# Packages the built MarkdownCity.app into a compressed DMG with an Applications shortcut.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${MC_MACOS_APP:-$ROOT/dist/macos/MarkdownCity.app}"
OUT="${MC_MACOS_DMG:-$ROOT/dist/macos/MarkdownCity.dmg}"
if [ ! -d "$APP" ]; then
  echo "Missing app bundle: $APP (run scripts/build-macos-app.sh first)" >&2
  exit 1
fi
STAGING="$(mktemp -d "${TMPDIR:-/tmp}/markdown-city-dmg.XXXXXX")"
trap 'rm -rf "$STAGING"' EXIT
cp -R "$APP" "$STAGING/MarkdownCity.app"
ln -s /Applications "$STAGING/Applications"
mkdir -p "$(dirname "$OUT")"
rm -f "$OUT"
hdiutil create -volname "Markdown City" -srcfolder "$STAGING" -ov -format UDZO "$OUT"
hdiutil verify "$OUT"
ls -lh "$OUT"
shasum -a 256 "$OUT"
