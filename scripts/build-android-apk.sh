#!/bin/bash
# Builds the release APK (signed with the generated release keystore) and copies it to dist/android/.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ -z "${JAVA_HOME:-}" ] && [ -d "/Applications/Android Studio.app/Contents/jbr/Contents/Home" ]; then
  export JAVA_HOME="/Applications/Android Studio.app/Contents/jbr/Contents/Home"
fi
if [ -z "${ANDROID_HOME:-}" ]; then
  if [ -d "/Volumes/SSD/Android/sdk" ]; then
    export ANDROID_HOME="/Volumes/SSD/Android/sdk"
  elif [ -n "${ANDROID_SDK_ROOT:-}" ]; then
    export ANDROID_HOME="$ANDROID_SDK_ROOT"
  fi
fi
if [ -z "${GRADLE_USER_HOME:-}" ] && [ -d "/Volumes/SSD/.gradle" ]; then
  export GRADLE_USER_HOME="/Volumes/SSD/.gradle"
fi
if [ -n "${JAVA_HOME:-}" ]; then
  export PATH="$JAVA_HOME/bin:$PATH"
fi
if [ -n "${ANDROID_HOME:-}" ]; then
  export PATH="$ANDROID_HOME/platform-tools:$PATH"
fi
GIT_COMMIT="${MC_GIT_COMMIT:-$(git -C "$ROOT" rev-parse HEAD 2>/dev/null || echo unknown)}"
cd "$ROOT/android"
./gradlew assembleRelease --console=plain -PgitCommit="$GIT_COMMIT" "$@"
OUT="$ROOT/dist/android"
mkdir -p "$OUT"
cp app/build/outputs/apk/release/app-release.apk "$OUT/markdown-city-release.apk"
if [ -n "${ANDROID_HOME:-}" ]; then
  APKSIGNER="$ANDROID_HOME/build-tools/36.0.0/apksigner"
  if [ ! -x "$APKSIGNER" ]; then
    APKSIGNER="$(find "$ANDROID_HOME/build-tools" -maxdepth 2 -type f -name apksigner 2>/dev/null | head -n 1 || true)"
  fi
else
  APKSIGNER=""
fi
if [ -z "$APKSIGNER" ] || [ ! -x "$APKSIGNER" ]; then
  echo "apksigner not found; set ANDROID_HOME with build-tools installed" >&2
  exit 1
fi
"$APKSIGNER" verify --verbose --print-certs "$OUT/markdown-city-release.apk" > "$OUT/apk-signature.txt"
ls -la "$OUT"
head -12 "$OUT/apk-signature.txt"
