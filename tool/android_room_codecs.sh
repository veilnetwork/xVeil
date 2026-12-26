#!/usr/bin/env bash
# Build test-only codecs from checked source archives on macOS.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
target=${2:-arm64}
case "$target" in
  arm64)
    : "${ANDROID_NDK_HOME:?Set ANDROID_NDK_HOME}"
    bin=$ANDROID_NDK_HOME/toolchains/llvm/prebuilt/darwin-x86_64/bin
    config=("-DCMAKE_TOOLCHAIN_FILE=$ANDROID_NDK_HOME/build/cmake/android.toolchain.cmake"
            -DANDROID_ABI=arm64-v8a -DANDROID_PLATFORM=android-24)
    ;;
  win64)
    config=(-DCMAKE_SYSTEM_NAME=Windows -DCMAKE_SYSTEM_PROCESSOR=x86_64
            -DCMAKE_C_COMPILER=x86_64-w64-mingw32-gcc)
    ;;
  *) echo "Choose arm64 or win64" >&2; exit 2 ;;
esac
cd "${1:?Pass a directory containing opus.tar.gz and libvpx.tar.gz}"
shasum -a 256 -c <<'SUMS'
6ffcb593207be92584df15b32466ed64bbec99109f007c82205f0194572411a1  opus.tar.gz
1020f184046187baa2985dbde38e0691f49c44088bca7a1842b0236c6081dc0a  libvpx.tar.gz
SUMS
dest=$PWD/$target
scratch=$(mktemp -d "$PWD/build.XXXXXXXX")
trap 'rm -rf "$scratch"' EXIT
tar -xzf opus.tar.gz -C "$scratch"
tar -xzf libvpx.tar.gz -C "$scratch"
cd "$scratch"
cmake -S opus-1.6.1 -B audio -DCMAKE_BUILD_TYPE=Release \
  "${config[@]}" \
  -DCMAKE_INSTALL_PREFIX="$dest" -DCMAKE_POSITION_INDEPENDENT_CODE=ON \
  -DOPUS_BUILD_PROGRAMS=OFF -DOPUS_BUILD_TESTING=OFF
cmake --build audio --target install -j 6
cd libvpx-1.17.0
if [[ "$target" == arm64 ]]; then
  export CC="$bin/aarch64-linux-android24-clang" CXX="$bin/aarch64-linux-android24-clang++"
  export AR="$bin/llvm-ar" RANLIB="$bin/llvm-ranlib" STRIP="$bin/llvm-strip"
else
  export CC=x86_64-w64-mingw32-gcc CXX=x86_64-w64-mingw32-g++
  export AR=x86_64-w64-mingw32-ar RANLIB=x86_64-w64-mingw32-ranlib STRIP=x86_64-w64-mingw32-strip
fi
export LD="$CC"
./configure --target=generic-gnu --prefix="$dest" --enable-pic \
  --disable-examples --disable-tools --disable-unit-tests --disable-docs --disable-vp9
make -j6
make install
if [[ "$target" == win64 ]]; then
  "$CC" -O2 -Wall -Wextra -Werror -shared -static -I"$dest/include" -I"$dest/include/opus" \
    "$root/test/native/yggdrasil_codec_probe.c" "$dest/lib/libopus.a" "$dest/lib/libvpx.a" \
    -lm -o "$dest/room-codecs.dll"
fi
