#!/bin/bash
# Builds the release APK (signed with the generated release keystore) and copies it to dist/android/.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
export ANDROID_HOME="${ANDROID_HOME:-/Volumes/SSD/Android/sdk}"
export GRADLE_USER_HOME="${GRADLE_USER_HOME:-/Volumes/SSD/.gradle}"
export PATH="$JAVA_HOME/bin:$ANDROID_HOME/platform-tools:$PATH"
cd "$ROOT/android"
./gradlew assembleRelease --console=plain
OUT="$ROOT/dist/android"
mkdir -p "$OUT"
cp app/build/outputs/apk/release/app-release.apk "$OUT/markdown-city-release.apk"
APKSIGNER="$ANDROID_HOME/build-tools/36.0.0/apksigner"
"$APKSIGNER" verify --verbose --print-certs "$OUT/markdown-city-release.apk" > "$OUT/apk-signature.txt"
ls -la "$OUT"
head -12 "$OUT/apk-signature.txt"
