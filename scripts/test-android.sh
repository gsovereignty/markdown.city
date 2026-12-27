#!/bin/bash
# Runs the Android JVM unit tests (crypto vectors, conflict, leak test, local-relay sync).
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
export JAVA_HOME="${JAVA_HOME:-/Applications/Android Studio.app/Contents/jbr/Contents/Home}"
export ANDROID_HOME="${ANDROID_HOME:-/Volumes/SSD/Android/sdk}"
export GRADLE_USER_HOME="${GRADLE_USER_HOME:-/Volumes/SSD/.gradle}"
export PATH="$JAVA_HOME/bin:$PATH"
cd "$ROOT/android"
./gradlew testDebugUnitTest --console=plain --info "$@" 2>&1 | grep -E 'VectorTest|PASSED|FAILED|SKIPPED|BUILD|tests completed' | tail -60
