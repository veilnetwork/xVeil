#!/usr/bin/env bash
# Build the native Rust libraries for xVeil's MOBILE targets and stage the
# artifacts exactly where each Flutter plugin's podspec / gradle expects them,
# so a subsequent `flutter build ios|apk` Just Works.
#
#   ios      veilclient_ffi (device/sim arm64) -> veil_flutter/ios/Frameworks/
#            veil_media + WebRTC (matching device/sim arm64) -> veil_media/ios/Frameworks/
#            hidden_volume_ffi (device+sim) -> hidden_volume/ios/*.xcframework
#   android  per-ABI .so for both plugins (handled by each plugin's gradle
#            cargo-ndk task on `flutter build apk`; this just preflights the
#            toolchain and can pre-build via the submodule scripts)
#
# Both mobile libs are built with the in-process node (`node-embedded`) — the
# only way to run a veil node on iOS (no subprocess) and the deniable posture on
# Android. RocksDB stays OFF mobile (in-memory DHT) to keep the binary small.
#
# Usage:
#   scripts/build-mobile.sh ios          # device slice, stage into plugins
#   scripts/build-mobile.sh ios --sim    # simulator slice instead of device
#   scripts/build-mobile.sh android      # preflight + build per-ABI .so
#
# Prerequisites (see each submodule script for detail):
#   iOS:     Xcode + CLT; rustup target add aarch64-apple-ios \
#                          aarch64-apple-ios-sim x86_64-apple-ios
#   Android: cargo install cargo-ndk; export ANDROID_NDK_HOME=...; \
#            rustup target add aarch64-linux-android armv7-linux-androideabi \
#                              x86_64-linux-android
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VEIL="$ROOT/third_party/veil"

# One rule for which network these binaries belong to, shared with every other
# build path (scripts/veil-network.sh) and mirrored by the Dart half.
PROFILE="${PROFILE:-release}"   # mobile builds are release unless told otherwise
# shellcheck source=scripts/veil-network.sh
source "$(dirname "${BASH_SOURCE[0]}")/veil-network.sh"
HV="$ROOT/third_party/hidden-volume"

PLATFORM="${1:-}"
SIM=false
[[ "${2:-}" == "--sim" ]] && SIM=true

die() { echo "error: $*" >&2; exit 1; }

# The Flutter plugin resolves its FFI exports at runtime. It needs the
# archives only. The standalone Swift packager requires generated headers
# and reads a fixed target/ even when Cargo writes to an external directory.
build_ios_storage() (
  cd "$HV"
  export IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET:-13.0}"
  export CARGO_TARGET_DIR="${CARGO_TARGET_DIR:-$HV/target}/hidden-volume"
  local profile=release
  local flags=(--locked -p hidden-volume-ffi)
  if [[ "$PROFILE" == release ]]; then
    flags+=(--release)
  else
    profile=debug
  fi
  local target
  local libs=()
  for target in aarch64-apple-ios aarch64-apple-ios-sim x86_64-apple-ios; do
    cargo build "${flags[@]}" --target "$target"
    libs+=("$CARGO_TARGET_DIR/$target/$profile/libhidden_volume_ffi.a")
  done

  local plugin="$HV/experimental/flutter_plugin/hidden_volume/ios"
  local bundle=HiddenVolumeFFI.xcframework
  local stage
  mkdir -p "$plugin"
  stage=$(mktemp -d "$plugin/ios-storage.XXXXXXXX")
  trap 'rm -rf -- "$stage"' EXIT
  lipo -create "${libs[1]}" "${libs[2]}" -output "$stage/libhidden_volume_ffi.a"
  xcodebuild -create-xcframework -library "${libs[0]}" \
    -library "$stage/libhidden_volume_ffi.a" -output "$stage/$bundle"
  if [[ -d "$plugin/$bundle" ]]; then
    mv "$plugin/$bundle" "$stage/previous"
  fi
  if ! mv "$stage/$bundle" "$plugin/$bundle"; then
    if [[ -d "$stage/previous" ]]; then
      mv "$stage/previous" "$plugin/$bundle" || trap - EXIT
    fi
    exit 1
  fi
)

build_ios() {
  if [[ -n "${CARGO_TARGET_DIR:-}" && "$CARGO_TARGET_DIR" != /* ]]; then
    export CARGO_TARGET_DIR="$PWD/$CARGO_TARGET_DIR"
  fi
  command -v xcodebuild >/dev/null || die "Xcode not found (xcodebuild missing)"

  # veil: device by default; simulator slice with --sim (the veil_flutter
  # podspec vendors a SINGLE libveilclient_ffi.a, so device and simulator are
  # mutually exclusive — rebuild with --sim to switch).
  local veil_triple="aarch64-apple-ios"
  $SIM && veil_triple="aarch64-apple-ios-sim"

  # STATED, not defaulted. veil's own script defaults to production-seeds, so
  # an iOS build followed a rule of its own — fine while iOS was release-only,
  # wrong the moment a development build wants the testnet.
  echo "==> veilclient_ffi for $veil_triple ($SEED_FEATURE,node-embedded)"
  "$VEIL/scripts/build-mobile.sh" --target "$veil_triple" \
    --features "$SEED_FEATURE,node-embedded,packet-tunnel"

  # Cargo writes to CARGO_TARGET_DIR when it is set — a machine with a small
  # system disk builds that way, and then `<repo>/target` never exists. This
  # said "expected staticlib missing" about a library that had just been built
  # (report27 context: the Android half of the same assumption shipped a stale
  # .so to a phone instead of failing).
  local a="${CARGO_TARGET_DIR:-$VEIL/target}/$veil_triple/release/libveilclient_ffi.a"
  [[ -f "$a" ]] || die "expected staticlib missing: $a"
  local dest="$VEIL/flutter/veil_flutter/ios/Frameworks"
  mkdir -p "$dest"
  cp "$a" "$dest/libveilclient_ffi.a"
  echo "    staged -> $dest/libveilclient_ffi.a"

  # Group-call media is another process-global FFI surface. Its archive must
  # match the currently selected device/simulator slice exactly, just like
  # veilclient_ffi above.
  # WebRTC forces lld for host protoc even when use_lld=false. The
  # bundled linker cannot read arm64e.x1 in macOS 27 SDK stubs. Select
  # a compatible host SDK without changing the iOS SDK or the checkout.
  local sdk host_sdk
  sdk=$(xcrun --sdk macosx --show-sdk-version)
  host_sdk="${XVEIL_WEBRTC_HOST_SDK:-}"
  if [[ -z "$host_sdk" && "${sdk%%.*}" -ge 27 && -d /Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk ]]; then
    host_sdk=/Library/Developer/CommandLineTools/SDKs/MacOSX26.sdk
  fi
  echo "==> veil_media for $veil_triple (Opus + VP8, native RTP path)"
  (
    if [[ -n "$host_sdk" ]]; then
      [[ -d "$host_sdk" ]] || die "macOS host SDK missing: $host_sdk"
      export XVEIL_WEBRTC_HOST_SDK="$host_sdk"
      export XVEIL_DEPOT_TOOLS="${DEPOT_TOOLS:-${WEBRTC_ROOT:-$HOME/Projects/veilnetwork/webrtc-checkout}/depot_tools}"
      export DEPOT_TOOLS="$ROOT/scripts/ios-host-tools"
    fi
    if $SIM; then
      "$VEIL/flutter/veil_media/ios/build_veil_media_ios.sh" --sim
    else
      "$VEIL/flutter/veil_media/ios/build_veil_media_ios.sh"
    fi
  )

  build_ios_storage

  echo
  echo "iOS artifacts staged. Next:"
  echo "  (cd ios && pod install) && flutter build ios"
  if $SIM; then
    echo "  NOTE: simulator slice staged — rebuild without --sim for a device build."
  fi
}

build_android() {
  command -v cargo-ndk >/dev/null || die "cargo-ndk not installed (cargo install cargo-ndk)"
  [[ -n "${ANDROID_NDK_HOME:-}" ]] || die "ANDROID_NDK_HOME is not set (point it at your NDK)"

  # ONE of the two plugins builds itself; the other does not, and this script
  # used to claim both did.
  #
  # veil_flutter's gradle module has cargo-ndk wiring and rebuilds its per-ABI
  # .so on every `flutter build apk`. hidden_volume's module has no cargo step
  # at all — it bundles whatever already sits in its `jniLibs/`, a directory
  # that is gitignored. So nothing rebuilt it, nothing noticed it going stale,
  # and between 2026-08-02 and 2026-08-05 every APK shipped a hidden-volume
  # library older than the Dart bindings talking to it. The runtime checksum
  # guard refused to open the container rather than calling through mismatched
  # signatures, so what a device showed was onboarding failing outright —
  # while every gate on every machine stayed green, because no gate builds an
  # APK and no APK build touches that library.
  #
  # Hence: build it here, in the path `builder.py android` actually takes.
  echo "==> hidden_volume per-ABI .so — gradle will NOT build these"
  "$HV/scripts/build-android.sh"

  echo
  echo "Toolchain OK (cargo-ndk + NDK present)."
  echo "veil_flutter builds its own .so during the gradle build; run:"
  echo "  flutter build apk            # or: flutter run on a device/emulator"
  echo
  echo "To pre-build veil's .so without gradle (CI / offline):"
  echo "  (cd $VEIL && ./scripts/build-mobile.sh --target aarch64-linux-android)"
}

case "$PLATFORM" in
  ios)     build_ios ;;
  android) build_android ;;
  *) die "usage: $0 ios [--sim] | android" ;;
esac
