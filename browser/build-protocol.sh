#!/bin/sh
set -eu
cd "$(dirname "$0")"
: "${CARGO_TARGET_DIR:?Set a dedicated absolute build directory outside the checkout}"
case "$CARGO_TARGET_DIR" in /*) ;; *) exit 2 ;; esac
export RUSTFLAGS="${RUSTFLAGS:-} --cfg getrandom_backend=\"wasm_js\""
cargo build --manifest-path protocol/Cargo.toml --locked --release --target wasm32-unknown-unknown
wasm-bindgen --target web --out-dir web/protocol --out-name veil \
  "$CARGO_TARGET_DIR/wasm32-unknown-unknown/release/xveil_browser_protocol.wasm"
