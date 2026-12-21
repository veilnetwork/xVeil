#!/usr/bin/env bash
# Build macOS WITHOUT an Apple Developer account.
#
#   scripts/build-macos-adhoc.sh [debug|release]     (default: release)
#
# Why this exists: `flutter build macos` cannot run at all on a machine with
# no Apple account -- DEBUG included, not just release. Both the app and the
# PacketTunnel extension ask for
# `com.apple.developer.networking.networkextension`, which is a RESTRICTED
# entitlement: Xcode refuses to sign it without a provisioning profile, and no
# profile can be minted without a (paid) account. The build compiles
# everything and then fails at the signing step.
#
# What this trades away: the VPN. It signs ad-hoc against
# {Debug,Release}NoVpn.entitlements (the originals minus the networkextension
# key) and drops the PacketTunnel extension from the bundle. That costs
# nothing today -- the macOS VPN has never worked, for exactly this reason --
# but the result is an app WITHOUT packet tunnelling, not a signed release.
#
# What you still cannot do with the output: hand it to someone else without
# friction. An ad-hoc signature cannot be notarised, so Gatekeeper refuses it
# on another Mac until the recipient clears the quarantine attribute by hand.
# For real distribution, get a Developer ID and use the normal build.
#
# Keeping the VPN entitlement while signing ad-hoc is NOT an option: AMFI
# kills the process at launch (observed as "Killed: 9" with no output, and
# nothing in the app's own log — `codesign -dv --entitlements -` is what says
# why).
set -euo pipefail

cd "$(dirname "$0")/.."

CONFIG="${1:-release}"
case "$CONFIG" in
  debug)   XC_CONFIG=Debug;   ENTITLEMENTS=DebugNoVpn.entitlements ;;
  release) XC_CONFIG=Release; ENTITLEMENTS=ReleaseNoVpn.entitlements ;;
  *) echo "usage: $0 [debug|release]" >&2; exit 2 ;;
esac
APP="build/macos/Build/Products/$XC_CONFIG/xveil.app"

# Read the version from pubspec rather than defaulting to a placeholder: the
# error report names the build it came from, and a report that says "dev"
# cannot be tied to anything a tester actually has.
VERSION="${XVEIL_VERSION:-$(bash "$(dirname "${BASH_SOURCE[0]}")/pubspec-version.sh")}"
if [[ -z "$VERSION" ]]; then
  echo "cannot read 'version:' from pubspec.yaml" >&2
  exit 1
fi
VEIL_BUILD_VERSION="${XVEIL_VEIL_VERSION:-$(git -C third_party/veil describe --tags --always --dirty 2>/dev/null || echo '?')}"
HV_BUILD_VERSION="${XVEIL_HV_VERSION:-$(git -C third_party/hidden-volume describe --tags --always --dirty 2>/dev/null || echo '?')}"

# The debug hook is opt-in at COMPILE time -- soak_hook.dart reads a
# `bool.fromEnvironment`, so a build without the define has no hook at all and
# no way to gain one later. Without a pass-through here, a macOS stand build
# cannot be driven: /health answers nothing and it looks like a node that
# failed to bootstrap. (The Android path has the same shape; it cost an hour
# there on 2026-08-05 before the define was found.)
HOOK_DEFINE=()
case "${XVEIL_DEBUG_HOOK:-}" in
  1|true|yes)
    HOOK_DEFINE=(--dart-define=XVEIL_DEBUG_HOOK=true)
    echo "    debug hook: ON (stand build — do not hand this to a user)"
    # The PORT is compile-time for the same reason the flag is, and a stand
    # that needs TWO instances on one machine cannot separate them at launch:
    # both take the platform default, the second one's bind fails, and the
    # failure is swallowed into a devLog nobody can read without the hook that
    # just failed to start. Proven the slow way -- a second desktop build made
    # without this bound 38765 while its caller waited on 38767.
    if [[ -n "${XVEIL_DEBUG_HOOK_PORT:-}" ]]; then
      case "$XVEIL_DEBUG_HOOK_PORT" in
        ''|*[!0-9]*)
          echo "XVEIL_DEBUG_HOOK_PORT must be a number, got '$XVEIL_DEBUG_HOOK_PORT'" >&2
          exit 1
          ;;
      esac
      HOOK_DEFINE+=(--dart-define=XVEIL_DEBUG_HOOK_PORT="$XVEIL_DEBUG_HOOK_PORT")
      echo "    debug hook port: $XVEIL_DEBUG_HOOK_PORT"
    fi
    ;;
esac

REPORT_DEFINE=()
case "${XVEIL_DIAGNOSTICS:-}" in
  1|true|yes)
    [[ "$CONFIG" == release ]] || { echo "Diagnostics require release AOT" >&2; exit 1; }
    for unsafe in XVEIL_RELEASE_LOG XVEIL_DEBUG_HOOK VEIL_MEDIA_TEST_HOOKS; do
      case "${!unsafe:-}" in
        1|true|yes) echo "Diagnostics cannot be combined with $unsafe" >&2; exit 1 ;;
      esac
    done
    REPORT_DEFINE=(--dart-define=XVEIL_DIAGNOSTICS=true)
    ;;
esac

PUBLICATION_TIME_DEFINE=()
if [[ -n "${XVEIL_PUBLICATION_TIME:-}" ]]; then
  # This script can also be run directly, outside builder.py.
  pins=$(python3 -c 'import builder, json, os; print(json.dumps(builder.parse_publication_time(os.environ["XVEIL_PUBLICATION_TIME"]), separators=(",", ":")))')
  PUBLICATION_TIME_DEFINE=(--dart-define=XVEIL_PUBLICATION_TIME="$pins")
fi

UPLINK="$(python3 -B scripts/macos_yggdrasil.py --uplink)"
if [[ -n "$UPLINK" ]]; then
  PUB_ARGS_YGG=(--dart-define=XVEIL_YGG_UPLINK="$UPLINK")
else
  PUB_ARGS_YGG=()
fi

echo "==> flutter config ($CONFIG, version=$VERSION)"
PUB_ARGS=()
if [[ "${XVEIL_AOT_PACKAGE_ROOTS_READY:-}" == "1" ]]; then
  PUB_ARGS=(--no-pub)
fi
flutter build macos "--$CONFIG" --config-only "${PUB_ARGS[@]}" \
  --dart-define=XVEIL_VERSION="$VERSION" \
  --dart-define=XVEIL_VEIL_VERSION="$VEIL_BUILD_VERSION" \
  --dart-define=XVEIL_HV_VERSION="$HV_BUILD_VERSION" "${HOOK_DEFINE[@]}" \
  "${REPORT_DEFINE[@]}" "${PUBLICATION_TIME_DEFINE[@]}" "${PUB_ARGS_YGG[@]}"

echo "==> xcodebuild (ad-hoc, no VPN entitlement)"
# -derivedDataPath is NOT optional. Without it xcodebuild writes the app into
# ~/Library/Developer/Xcode/DerivedData/... while everything else here — the
# dylib bundling below, and anyone launching the result — looks in
# build/macos/. The two then diverge silently: the copy under build/macos keeps
# whatever Dart it was built with, so a "rebuild" appears to change nothing and
# every observation of the running app is of stale code. `flutter build macos`
# passes this itself, which is why the problem only shows up here. It cost an
# hour once; the check at the end is there so it cannot cost another.
# ONE ARCHITECTURE, AND THE REASON IS THE TOOLCHAIN, not a preference.
#
# Xcode CLT 26.6.0 changed `lipo`: `-verify_arch` now takes exactly one arch.
# Flutter's `thinFramework` still calls
#
#     lipo <binary> -verify_arch arm64 x86_64
#
# which that lipo answers with "requires exactly one input file" — so Flutter
# reports "does not contain architectures" about a binary its own `lipo -info`
# prints as fat with both. Measured here, after a toolchain update turned a
# working build into a failing one with nothing else changed:
#
#     lipo <binary> -verify_arch arm64            -> rc 0
#     lipo <binary> -verify_arch arm64 x86_64     -> rc 1
#
# Building for this machine's own arch keeps the arch list to one and the
# verification passes. That is honest for THIS script — it produces an ad-hoc
# build for the machine it runs on, which cannot be handed to anyone else
# anyway — and it is not a fix for release artifacts. The real fix is a Flutter
# that calls the new lipo correctly; when that lands, drop these two settings.
HOST_ARCH="$(uname -m)"
echo "==> building for $HOST_ARCH only (Flutter + CLT 26.6 lipo, see comment)"
xcodebuild -workspace macos/Runner.xcworkspace -scheme Runner -configuration "$XC_CONFIG" \
  -derivedDataPath build/macos \
  ARCHS="$HOST_ARCH" ONLY_ACTIVE_ARCH=YES \
  CODE_SIGN_IDENTITY=- CODE_SIGN_STYLE=Manual PROVISIONING_PROFILE_SPECIFIER= DEVELOPMENT_TEAM= \
  CODE_SIGN_ENTITLEMENTS="Runner/$ENTITLEMENTS" \
  build

echo "==> bundling native dylibs"
scripts/bundle-macos-dylibs.sh "$CONFIG"

# bundle-macos-dylibs.sh re-signs with the ORIGINAL entitlements, which puts
# the restricted VPN key back. Undo that, or the app is killed on launch.
echo "==> dropping the tunnel extension and re-signing without the VPN key"
rm -rf "$APP/Contents/Library/SystemExtensions" "$APP/Contents/PlugIns"
codesign --force --sign - --entitlements "macos/Runner/$ENTITLEMENTS" \
  --timestamp=none "$APP"

if codesign -dv --entitlements - "$APP" 2>&1 | grep -q networkextension; then
  echo "FAILED: the VPN entitlement is still present -- the app will be killed at launch" >&2
  exit 1
fi

# Prove the app carries the Dart that was just compiled, rather than whatever
# a previous build left in build/macos. Debug runs a kernel snapshot, release
# an AOT image; both contain the version string that was defined above.
FRAMEWORK="$APP/Contents/Frameworks/App.framework/Versions/A"
if [[ "$CONFIG" == "debug" ]]; then
  DART_IMAGE="$FRAMEWORK/Resources/flutter_assets/kernel_blob.bin"
else
  DART_IMAGE="$FRAMEWORK/App"
fi
# `grep -c`, not `grep -q`: -q exits at the first match and closes the pipe,
# `strings` then dies of SIGPIPE, and `set -o pipefail` reports the whole
# pipeline as failed — so the check condemned a perfectly fresh bundle.
if ! strings -a "$DART_IMAGE" 2>/dev/null | grep -cF "$VERSION" >/dev/null; then
  echo "FAILED: $DART_IMAGE does not contain version $VERSION — the bundle is" >&2
  echo "        stale, so anything you observe in it is of older code." >&2
  exit 1
fi

echo "OK: $APP (Dart image carries $VERSION)"
echo "Reminder: ad-hoc signed. On another Mac, run"
echo "  xattr -dr com.apple.quarantine /Applications/xveil.app"
