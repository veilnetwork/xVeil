#!/bin/sh
# Use a generated identity on an isolated stock node. No public discovery.
set -eu
cd "$(dirname "$0")/.."
bin=${1:?Pass an absolute path to the veil-cli executable}
case "$bin" in /*) ;; *) exit 2 ;; esac
umask 077
dir=$(mktemp -d "${TMPDIR:-/tmp}/xveil-web.XXXXXXXX")
pid=
backup=
cleanup() {
  for node in $pid $backup; do
    kill "$node" 2>/dev/null || true
    wait "$node" 2>/dev/null || true
    if kill -0 "$node" 2>/dev/null; then exit 1; fi
  done
  rm -rf "$dir"
}
trap cleanup EXIT
prepare_node() (
  cd "$1"
  HOME="$1" "$bin" config init -d 24 "$1/node.toml" >init.log 2>&1
  sed 's/^meeting_points = "all"$/meeting_points = "off"/' node.toml >test.toml
  grep -q '^meeting_points = "off"$' test.toml
  if grep -q '^\[\[listen\]\]' test.toml; then exit 1; fi
  cat >>test.toml <<CONFIG
[nat]
enabled = false
udp_reflector_bind = "127.0.0.1:$3"

[[listen]]
transport = "ws://127.0.0.1:$2/ws"
CONFIG
)
prepare_node "$dir" 18088 39999
if [ "${XVEIL_TEST_TUNNEL:-0}" != 1 ] && [ "${XVEIL_WEB_PAIR:-0}" != 1 ]; then
  mkdir "$dir/backup"
  prepare_node "$dir/backup" 18089 39998
  (
    cd "$dir/backup"
    HOME="$dir/backup" exec "$bin" -c "$dir/backup/test.toml" node run --foreground
  ) >"$dir/backup/node.log" 2>&1 &
  backup=$!
fi
pin=$(awk '/^node_id /{print substr($3,2,64)}' "$dir/test.toml")
test "${#pin}" = 64
(
  cd "$dir"
  HOME="$dir" exec "$bin" -c "$dir/test.toml" node run --foreground
) >"$dir/node.log" 2>&1 &
pid=$!
for _ in 1 2 3 4 5; do
  sleep 1
  kill -0 "$pid" || { tail -5 "$dir/node.log" >&2; exit 1; }
  if [ -n "$backup" ]; then
    kill -0 "$backup" || { tail -5 "$dir/backup/node.log" >&2; exit 1; }
    grep -q admin.bind "$dir/backup/node.log" || continue
  fi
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
  node --input-type=module - "$dir/test.toml" "$dir/backup/test.toml" >"$dir/rotation.json" <<'JS'
import { readFileSync, existsSync } from "node:fs";
import { signedEndpoint } from "./test/rotation.js";
import { label, valid } from "./src/discovery.js";
import assert from "node:assert/strict";
const [,key] = /^private_key = "([^"]+)"$/m.exec(readFileSync(process.argv[2],"utf8"));
const seed = Buffer.from(key,"base64"), now = Math.floor(Date.now()/1000);
const d = label("testnet", process.env.XVEIL_WEB_PAIR === "1" ? "pair-fixture" : "");
const events = ["old","new"].map((host,i)=>signedEndpoint(host,i+1,now-1+i,d,seed));
for (const event of events) assert.ok(valid(event,d,now,process.env.VEIL_TEST_PIN));
if (existsSync(process.argv[3])) {
  const config = readFileSync(process.argv[3],"utf8");
  const other = /^private_key = "([^"]+)"$/m.exec(config)[1];
  const pin = /^node_id = "([^"]+)"$/m.exec(config)[1];
  assert.notEqual(pin, process.env.VEIL_TEST_PIN);
  const backup = signedEndpoint("backup",3,now,d,Buffer.from(other,"base64"));
  assert.ok(valid(backup,d,now,pin));
  events.push(backup);
}
console.log(JSON.stringify(events));
JS
  VEIL_ROTATION=$(cat "$dir/rotation.json")
  export VEIL_ROTATION
  if [ "${XVEIL_WEB_PAIR:-0}" = 1 ]; then
    PAIR_PK=$(awk '/^public_key /{gsub(/"/,"",$3);print $3}' "$dir/test.toml")
    PAIR_NONCE=$(awk '/^nonce /{gsub(/"/,"",$3);print $3}' "$dir/test.toml")
    export PAIR_PK PAIR_NONCE
    (cd ..; flutter test --no-pub -r expanded test/native/browser_pair_live_test.dart)
  else
    VEIL_NATIVE_TEST=1 VEIL_CLI_TEST=1 node test/chrome.js
  fi
fi
grep -q session.open "$dir/node.log"
if [ -n "$backup" ]; then grep -q session.open "$dir/backup/node.log"; fi
