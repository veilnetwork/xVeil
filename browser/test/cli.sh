#!/bin/sh
# Use a generated identity on an isolated stock node. No public discovery.
set -eu
cd "$(dirname "$0")/.."
bin=${1:?Pass an absolute path to the veil-cli executable}
case "$bin" in /*) ;; *) exit 2 ;; esac
umask 077
dir=$(mktemp -d "${TMPDIR:-/tmp}/xveil-web.XXXXXXXX")
pid=
cleanup() {
  if [ -n "$pid" ]; then
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    if kill -0 "$pid" 2>/dev/null; then exit 1; fi
  fi
  rm -rf "$dir"
}
trap cleanup EXIT
(
  cd "$dir"
  export HOME="$dir"
  "$bin" config init -d 24 "$dir/node.toml" >init.log 2>&1
  sed 's/^meeting_points = "all"$/meeting_points = "off"/' node.toml >test.toml
  grep -q '^meeting_points = "off"$' test.toml
  if grep -q '^\[\[listen\]\]' test.toml; then exit 1; fi
  cat >>test.toml <<'CONFIG'
[nat]
enabled = false
udp_reflector_bind = "127.0.0.1:39999"

[[listen]]
transport = "ws://127.0.0.1:18088/ws"
CONFIG
)
pin=$(awk '/^node_id /{print substr($3,2,64)}' "$dir/test.toml")
test "${#pin}" = 64
(
  cd "$dir"
  export HOME="$dir"
  exec "$bin" -c "$dir/test.toml" node run --foreground
) >"$dir/node.log" 2>&1 &
pid=$!
for i in 1 2 3 4 5; do
  sleep 1
  kill -0 "$pid" || { tail -5 "$dir/node.log" >&2; exit 1; }
  grep -q admin.bind "$dir/node.log" && break
done
export VEIL_TEST_PIN="$pin"
node --input-type=module <<'JS'
import assert from "node:assert/strict";
import { nodeVerifier, probe } from "./src/tunnel.js";
const local = "ws://127.0.0.1:18088/ws";
const pin = process.env.VEIL_TEST_PIN;
const wrong = (pin[0] === "0" ? "1" : "0") + pin.slice(1);
assert.equal(await probe(local), true);
assert.equal(await (await nodeVerifier(wrong))(local), false);
assert.equal(await (await nodeVerifier(pin))(local), true);
console.log("Tunnel verifier rejected the wrong ID and confirmed the local Veil node");
JS
if [ "${XVEIL_TEST_TUNNEL:-0}" = 1 ]; then
  node test/tunnel-live.js --native
else
  # Sign both disposable addresses on the stand. Only public records
  # are passed to Chrome, never the temporary node's signing key.
  node --input-type=module - "$dir/test.toml" >"$dir/rotation.json" <<'JS'
import { readFileSync } from "node:fs";
import { signedEndpoint } from "./test/rotation.js";
import { label, valid } from "./src/discovery.js";
import assert from "node:assert/strict";
const [,key] = /^private_key = "([^"]+)"$/m.exec(readFileSync(process.argv[2],"utf8"));
const seed = Buffer.from(key,"base64"), now = Math.floor(Date.now()/1000);
const d = label("testnet", process.env.XVEIL_WEB_PAIR === "1" ? "pair-fixture" : "");
const events = ["old","new"].map((host,i)=>signedEndpoint(host,i+1,now-1+i,d,seed));
for (const event of events) assert.ok(valid(event,d,now,process.env.VEIL_TEST_PIN));
console.log(JSON.stringify(events));
JS
  VEIL_ROTATION=$(cat "$dir/rotation.json")
  export VEIL_ROTATION
  if [ "${XVEIL_WEB_PAIR:-0}" = 1 ]; then
    export PAIR_PK=$(awk '/^public_key /{gsub(/"/,"",$3);print $3}' "$dir/test.toml")
    export PAIR_NONCE=$(awk '/^nonce /{gsub(/"/,"",$3);print $3}' "$dir/test.toml")
    (cd ..; flutter test --no-pub -r expanded test/native/browser_pair_live_test.dart)
  else
    VEIL_NATIVE_TEST=1 VEIL_CLI_TEST=1 node test/chrome.js
  fi
fi
grep -q session.open "$dir/node.log"
