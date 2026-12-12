#!/usr/bin/env bash
# Use the same SDK on Windows x64 (unzip may be absent) and ARM64
# (no SDK archive). Flutter bootstraps the host Dart SDK with PowerShell.
set -euo pipefail

sdk="$(cygpath -u "${RUNNER_TEMP:?}")/flutter"
git clone --depth 1 --branch "${FLUTTER_VERSION:?}" \
  https://github.com/flutter/flutter.git "$sdk"
expected=559ffa3f75e7402d65a8def9c28389a9b2e6fe42
if [[ "$(git -C "$sdk" rev-parse HEAD)" != "$expected" ]]; then
  echo '::error::Flutter revision does not match the reviewed Windows SDK pin'
  exit 1
fi
cygpath -w "$sdk/bin" >> "${GITHUB_PATH:?}"
export PATH="$sdk/bin:$PATH"
flutter --version
flutter config --enable-windows-desktop
flutter precache --windows
