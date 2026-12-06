#!/usr/bin/env bash
# Exercise the production OS-vault adapter in a small sandboxed macOS app.
# Each operation runs in a fresh process. No existing xVeil profile or key is
# opened; the only keychain entry is a newly generated synthetic handle.
set -euo pipefail
[[ "$(uname -s)" == Darwin ]] || { echo 'macOS required' >&2; exit 2; }
export TMPDIR=/private/tmp/
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
REPORT="$(mktemp -d /private/tmp/xveil-vault-probe.XXXXXXXX)"
SOURCE="$REPORT/source"
printf 'Probe report: %s\n' "$REPORT"
python3 - "$ROOT/pubspec.lock" > "$REPORT/versions.txt" <<'PY'
import re, sys
lock = open(sys.argv[1]).read()
for name in ('flutter_secure_storage', 'flutter_secure_storage_darwin'):
    match = re.search(r'^  '+name+r':\n((?:    .+\n)+)', lock, re.M)
    assert match, name
    version = re.search(r'^    version: "([^"]+)"$', match[1], re.M)
    assert version, name
    print(version[1])
PY
FSS="$(sed -n '1p' "$REPORT/versions.txt")"
DARWIN="$(sed -n '2p' "$REPORT/versions.txt")"
flutter create --no-pub --empty --platforms=macos \
  --project-name xveil_vault_probe --org network.veil.test "$SOURCE" \
  > "$REPORT/create.log" 2>&1
cat > "$SOURCE/pubspec.yaml" <<YAML
name: xveil_vault_probe
description: Isolated synthetic keychain probe
publish_to: none
environment:
  sdk: ^3.12.0
dependencies:
  flutter:
    sdk: flutter
  flutter_secure_storage: "$FSS"
dependency_overrides:
  flutter_secure_storage_darwin: "$DARWIN"
flutter:
  uses-material-design: true
YAML
# Match the real app's deployment floor and CocoaPods settings. Current
# Xcode refuses the legacy 10.15/10.14 minima in Flutter's template/podspec.
cp "$ROOT/macos/Podfile" "$SOURCE/macos/Podfile"
python3 - "$SOURCE/macos/Runner.xcodeproj/project.pbxproj" <<'PYTHON'
from pathlib import Path
import re, sys
path = Path(sys.argv[1])
path.write_text(re.sub(r'MACOSX_DEPLOYMENT_TARGET = 10\.[0-9]+;',
                       'MACOSX_DEPLOYMENT_TARGET = 12.0;', path.read_text()))
PYTHON
cp "$ROOT/lib/data/storage/trusted_renewal_vault.dart" "$SOURCE/lib/trusted_renewal_vault.dart"
sed 's|package:xveil/data/storage/trusted_renewal_vault.dart|trusted_renewal_vault.dart|' \
  "$ROOT/scripts/probes/trusted_renewal_vault_probe.dart" > "$SOURCE/lib/main.dart"
(
  cd "$SOURCE"
  flutter pub get --offline > "$REPORT/pub-get.log" 2>&1
  # Build only the host architecture. Flutter's native-assets packaging in
  # this SDK misreads the multi-architecture ARCHS field as one name.
  flutter build macos --release --config-only --no-pub > "$REPORT/build.log" 2>&1
  xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner \
    -configuration Release -derivedDataPath build/macos \
    ARCHS="$(uname -m)" ONLY_ACTIVE_ARCH=YES \
    CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual \
    PROVISIONING_PROFILE_SPECIFIER= DEVELOPMENT_TEAM= \
    CODE_SIGN_ENTITLEMENTS=Runner/Release.entitlements build \
    >> "$REPORT/build.log" 2>&1
)
APP="$SOURCE/build/macos/Build/Products/Release/xveil_vault_probe.app"
codesign -d --entitlements :- "$APP" > "$REPORT/entitlements.plist" 2>"$REPORT/codesign.log"
python3 - "$APP/Contents/MacOS/xveil_vault_probe" "$REPORT" <<'PY'
import os, plistlib, subprocess, sys, uuid
from pathlib import Path
exe, report = sys.argv[1], Path(sys.argv[2])
with (report / 'entitlements.plist').open('rb') as f:
    entitlements = plistlib.load(f)
assert entitlements.get('com.apple.security.app-sandbox') is True, entitlements
handle = uuid.uuid4().hex
(report / 'handle.txt').write_text(handle + '\n')
env = {**os.environ, 'XVEIL_VAULT_PROBE_HANDLE': handle}

def mode(name):
    with (report / f'{name}.log').open('w') as output:
        result = subprocess.run(
            [exe], env={**env, 'XVEIL_VAULT_PROBE_MODE': name},
            stdout=output, stderr=subprocess.STDOUT, timeout=45,
        )
    contents = (report / f'{name}.log').read_text(errors='replace')
    if result.returncode != 0 or f'XVEIL_VAULT_PROBE:{handle}:{name}:ok' not in contents:
        raise RuntimeError(f'{name} failed; see {report / (name+".log")}')
    print(f'{name}: passed', flush=True)

try:
    mode('enroll')
    mode('verify')
finally:
    # Unique fixture handle only, even if setup or verification fails.
    mode('forget')
mode('absent')
PY
# Keep the report and the isolated bundle for reproducible evidence. The
# probe processes have exited and the fixture key has been deleted.
echo "PASS: sandboxed keychain write, cold read, deletion and cold absence. $REPORT"
