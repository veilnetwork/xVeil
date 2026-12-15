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
VEIL_TEST_PIN="$pin" VEIL_NATIVE_TEST=1 VEIL_CLI_TEST=1 node test/chrome.js
grep -q session.open "$dir/node.log"
