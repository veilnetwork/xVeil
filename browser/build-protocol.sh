#!/bin/sh
set -eu
cd "$(dirname "$0")"
: "${CARGO_TARGET_DIR:?Set a dedicated absolute build directory outside the checkout}"
case "$CARGO_TARGET_DIR" in /*) ;; *) exit 2 ;; esac
# Panic locations are compiled into WASM. Avoid embedding the builder's
# home, SDK or checkout path in the public artifact, including paths with spaces.
sep=$(printf '\037')
flags=${CARGO_ENCODED_RUSTFLAGS:-}
if [ -z "$flags" ] && [ -n "${RUSTFLAGS:-}" ]; then
  flags=$(printf '%s' "$RUSTFLAGS" | tr ' ' '\037')
fi
flags="${flags:+$flags$sep}--cfg${sep}getrandom_backend=\"wasm_js\""
for path in "$HOME" "${CARGO_HOME:-$HOME/.cargo}" "$(rustc --print sysroot)" "$CARGO_TARGET_DIR" "$(cd .. && pwd -P)"; do
  flags="$flags$sep--remap-path-prefix=$path=/build"
done
export CARGO_ENCODED_RUSTFLAGS="$flags"
cargo build --manifest-path protocol/Cargo.toml --locked --release --target wasm32-unknown-unknown
wasm-bindgen --target web --out-dir web/protocol --out-name veil \
  "$CARGO_TARGET_DIR/wasm32-unknown-unknown/release/xveil_browser_protocol.wasm"

dart compile wasm --no-source-maps -o web/protocol/space.wasm tool/space_policy.dart
dart compile wasm --no-source-maps -o web/protocol/history.wasm tool/history_reader.dart
