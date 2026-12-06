#!/usr/bin/env bash
# The same production vault adapter on an attached, explicitly selected
# Android test device. Never update or clear the real xVeil package.
set -euo pipefail
export TMPDIR=/private/tmp/
[[ $# == 1 ]] || { echo "Usage: $0 <adb serial>" >&2; exit 2; }
SERIAL="$1"
ADB="$(command -v adb)"
"$ADB" -s "$SERIAL" get-state | grep -qx device
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
REPORT="$(mktemp -d /private/tmp/xveil-android-vault-probe.XXXXXXXX)"
SOURCE="$REPORT/source"
PACKAGE=network.veil.test.xveil_vault_probe
# Refuse to overwrite any existing package, even a previous probe.
if "$ADB" -s "$SERIAL" shell pm path "$PACKAGE" | grep -q '^package:'; then
  echo "Probe package already present; refusing to overwrite it" >&2
  exit 2
fi
printf 'Probe report: %s\n' "$REPORT"
FSS="$(python3 - "$ROOT/pubspec.lock" <<'PY'
import re, sys
lock = open(sys.argv[1]).read()
m = re.search(r'^  flutter_secure_storage:\n((?:    .+\n)+)', lock, re.M)
assert m
print(re.search(r'^    version: "([^"]+)"$', m[1], re.M)[1])
PY
)"
flutter create --no-pub --empty --platforms=android \
  --project-name xveil_vault_probe --org network.veil.test "$SOURCE" \
  > "$REPORT/create.log" 2>&1
cat > "$SOURCE/pubspec.yaml" <<YAML
name: xveil_vault_probe
description: Isolated synthetic key store probe
publish_to: none
environment:
  sdk: ^3.12.0
dependencies:
  flutter:
    sdk: flutter
  flutter_secure_storage: "$FSS"
flutter:
  uses-material-design: true
YAML
cp "$ROOT/lib/data/storage/trusted_renewal_vault.dart" "$SOURCE/lib/trusted_renewal_vault.dart"
sed 's|package:xveil/data/storage/trusted_renewal_vault.dart|trusted_renewal_vault.dart|' \
  "$ROOT/scripts/probes/trusted_renewal_vault_probe.dart" > "$SOURCE/lib/main.dart"
ACTIVITY="$(find "$SOURCE/android/app/src/main" -name MainActivity.kt -print -quit)"
test -f "$ACTIVITY"
cat > "$ACTIVITY" <<'KOTLIN'
package network.veil.test.xveil_vault_probe

import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "xveil/synthetic_vault_probe")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "arguments" -> result.success(mapOf(
                        "mode" to intent.getStringExtra("probe_mode"),
                        "handle" to intent.getStringExtra("probe_handle")
                    ))
                    "complete" -> {
                        Log.i("XVeilVaultProbe", call.arguments as String)
                        result.success(null)
                        finishAndRemoveTask()
                    }
                    else -> result.notImplemented()
                }
            }
    }
}
KOTLIN
ABI="$("$ADB" -s "$SERIAL" shell getprop ro.product.cpu.abi | tr -d '\r')"
case "$ABI" in
  arm64-v8a) PLATFORM=android-arm64 ;;
  armeabi-v7a) PLATFORM=android-arm ;;
  x86_64) PLATFORM=android-x64 ;;
  *) echo "Unsupported test ABI: $ABI" >&2; exit 2 ;;
esac
(
  cd "$SOURCE"
  flutter pub get --offline > "$REPORT/pub-get.log" 2>&1
  flutter build apk --release --no-pub --target-platform "$PLATFORM" \
    > "$REPORT/build.log" 2>&1
)
APK="$SOURCE/build/app/outputs/flutter-apk/app-release.apk"
"$ADB" -s "$SERIAL" install "$APK" > "$REPORT/install.log" 2>&1
python3 - "$ADB" "$SERIAL" "$PACKAGE" "$REPORT" <<'PY'
import subprocess, sys, time, uuid
from pathlib import Path
adb, serial, package, report = sys.argv[1:4] + [Path(sys.argv[4])]
handle = uuid.uuid4().hex
(report / 'handle.txt').write_text(handle + '\n')
prefix = [adb, '-s', serial]

def run(*args, check=True):
    return subprocess.run([*prefix, *args], text=True, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, check=check, timeout=15)

def stop():
    run('shell', 'am', 'force-stop', package)
    assert not run('shell', 'pidof', package, check=False).stdout.strip()

def mode(name):
    stop()
    launch = run('shell', 'am', 'start', '-W', '-n', package+'/.MainActivity',
                 '--es', 'probe_mode', name, '--es', 'probe_handle', handle)
    (report / (name+'-launch.log')).write_text(launch.stdout)
    deadline = time.monotonic() + 35
    marker = f'XVEIL_VAULT_PROBE:{handle}:{name}:'
    while time.monotonic() < deadline:
        log = run('logcat', '-d', '-s', 'XVeilVaultProbe:I').stdout
        rows = [row for row in log.splitlines() if marker in row]
        if rows:
            (report / (name+'.log')).write_text('\n'.join(rows)+'\n')
            assert rows[-1].endswith(marker+'ok'), rows[-1]
            stop()
            print(name+': passed', flush=True)
            return
        time.sleep(.5)
    raise RuntimeError(f'{name} timed out; see launch log')

try:
    try:
        mode('enroll')
        mode('verify')
    finally:
        mode('forget')
    mode('absent')
finally:
    # Only the package installed by this script. The user's xVeil data stays put.
    stop()
    run('uninstall', package)
    assert 'package:' not in run('shell', 'pm', 'path', package, check=False).stdout
PY
echo "PASS: Android key store write, cold read, deletion and cold absence. $REPORT"
