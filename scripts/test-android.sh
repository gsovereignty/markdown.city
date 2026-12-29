#!/bin/bash
# Runs the Android JVM unit tests (crypto vectors, conflict, leak test, local-relay sync).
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
cd "$ROOT/android"
./gradlew testDebugUnitTest --console=plain --info "$@" 2>&1 | grep -E 'VectorTest|PASSED|FAILED|SKIPPED|BUILD|tests completed' | tail -60
