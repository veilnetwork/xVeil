#!/usr/bin/env bash
# Source before Flutter tests, or run with GITHUB_ENV set. These are isolated
# Linux CI test libraries, not release artifacts. Fresh per-checkout targets
# prevent a cached library from silently standing in for the selected source.
set -euo pipefail

if [[ "$(uname -s)" != Linux ]]; then
  printf '%s\n' 'Native CI preparation requires a Linux runner' >&2
  exit 1
fi

native_test_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
native_test_temp="${RUNNER_TEMP:-${TMPDIR:-/tmp}}"
native_test_hv_target="$(mktemp -d "$native_test_temp/xveil-hv-tests.XXXXXXXX")"
native_test_veil_target="$(mktemp -d "$native_test_temp/xveil-veil-tests.XXXXXXXX")"

CARGO_TARGET_DIR="$native_test_hv_target" cargo build --release --locked \
  --manifest-path "$native_test_root/third_party/hidden-volume/Cargo.toml" \
  -p hidden-volume-ffi
CARGO_TARGET_DIR="$native_test_veil_target" cargo build --release --locked \
  --manifest-path "$native_test_root/third_party/veil/Cargo.toml" \
  -p veilclient-ffi \
  --features node-embedded,packet-tunnel,allow-empty-seeds,test-low-difficulty

# The multi-device harness drives real nodes through veil-cli, so the deploy
# gate needs the CLI from the SAME build as the library above, not whatever a
# runner happens to have on PATH. Match the embedded node: BoringSSL and
# no optional C++ RocksDB cold store (which needs Veil-specific CXXFLAGS).
CARGO_TARGET_DIR="$native_test_veil_target" cargo build --release --locked \
  --manifest-path "$native_test_root/third_party/veil/Cargo.toml" \
  -p veil-cli --no-default-features \
  --features tls-boring,allow-empty-seeds,test-low-difficulty

export XVEIL_HV_DYLIB="$native_test_hv_target/release/libhidden_volume_ffi.so"
export VEIL_FFI_DYLIB="$native_test_veil_target/release/libveilclient_ffi.so"
export HIDDEN_VOLUME_FFI_DYLIB="$XVEIL_HV_DYLIB"
export XVEIL_E2E_VEIL_CLI="$native_test_veil_target/release/veil-cli"
# Fresh isolates resolve sonames too; explicit test handles alone do not make
# glibc RTLD_LOCAL symbols global.
export LD_LIBRARY_PATH="$native_test_veil_target/release:$native_test_hv_target/release${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"

# Actually load both libraries and check entrypoints used by storage workers
# and the embedded node. File presence alone misses wrong/stale build outputs.
python3 - <<'PY'
import ctypes
import hashlib
import os
from pathlib import Path

for variable, symbols in {
    'XVEIL_HV_DYLIB': [
        'uniffi_hidden_volume_ffi_fn_constructor_spacehandle_open',
        'uniffi_hidden_volume_ffi_fn_constructor_spacehandle_create_with_padding',
    ],
    'VEIL_FFI_DYLIB': ['veil_abi_contract_hash', 'veil_config_init'],
}.items():
    path = Path(os.environ[variable])
    if not path.is_absolute() or not path.is_file():
        raise RuntimeError(f'{variable}: native test library missing')
    library = ctypes.CDLL(str(path))
    for symbol in symbols:
        getattr(library, symbol)
    print(f'{variable}: load/entrypoints OK; sha256={hashlib.sha256(path.read_bytes()).hexdigest()}')
PY

if [[ -n "${GITHUB_ENV:-}" ]]; then
  printf 'XVEIL_HV_DYLIB=%s\nVEIL_FFI_DYLIB=%s\nHIDDEN_VOLUME_FFI_DYLIB=%s\nXVEIL_E2E_VEIL_CLI=%s\nLD_LIBRARY_PATH=%s\n' \
    "$XVEIL_HV_DYLIB" "$VEIL_FFI_DYLIB" "$HIDDEN_VOLUME_FFI_DYLIB" \
    "$XVEIL_E2E_VEIL_CLI" "$LD_LIBRARY_PATH" >> "$GITHUB_ENV"
fi
