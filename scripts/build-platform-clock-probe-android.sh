#!/usr/bin/env bash
# Build a separate, diagnostic-only Android app containing the production
# Dart boot/elapsed readers and LocalBootClock bridge. Never install or modify
# a normal xVeil app/profile. The caller may install the printed APK on a stand.
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
VERSION="$(bash "$ROOT/scripts/pubspec-version.sh" "$ROOT")"
if [[ "$(uname -s)" == Darwin ]]; then
  export TMPDIR=/private/tmp/
fi
WORK="$(mktemp -d "${TMPDIR:-/tmp}/xveil-platform-android.XXXXXX")"
APP="$WORK/app"
flutter create --no-pub --platforms=android \
  --project-name clockplatformprobe --org network.veil.qa "$APP"
cat > "$APP/pubspec.yaml" <<'PUBSPEC'
name: clockplatformprobe
description: Isolated xVeil clock platform stand
publish_to: none
version: 0.0.1+1
environment:
  sdk: '>=3.12.0 <4.0.0'
dependencies:
  flutter:
    sdk: flutter
  crypto: 3.0.7
  ffi: 2.2.0
flutter:
  uses-material-design: true
PUBSPEC
mkdir -p "$APP/lib/core" "$APP/android/app/src/main/kotlin/network/veil/xveil"
cp "$ROOT"/lib/core/{boot_session_clock,boot_session_clock_native,continuous_elapsed_clock}.dart "$APP/lib/core/"
cp "$ROOT/android/app/src/main/kotlin/network/veil/xveil/LocalBootClock.kt" \
  "$APP/android/app/src/main/kotlin/network/veil/xveil/"
cp "$ROOT/tool/platform_clock_android/MainActivity.kt" \
  "$APP/android/app/src/main/kotlin/network/veil/qa/clockplatformprobe/MainActivity.kt"
sed 's/package:xveil\/core/package:clockplatformprobe\/core/g' \
  "$ROOT/tool/platform_clock_android/main.dart" > "$APP/lib/main.dart"
(
  cd "$APP"
  flutter pub get --offline
  flutter build apk --debug --target-platform android-arm64 --no-pub \
    --dart-define=XVEIL_VERSION="$VERSION"
)
printf 'Probe APK (network.veil.qa.clockplatformprobe): %s\n' \
  "$APP/build/app/outputs/flutter-apk/app-debug.apk"
