#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
bin=${1:?Pass the path to the native browser_hello executable}
log=$(mktemp)
"$bin" --negative >"$log" &
pid=$!
cleanup() {
  kill "$pid" 2>/dev/null || true
  wait "$pid" 2>/dev/null || true
  rm -f "$log"
}
trap cleanup EXIT
for i in 1 2 3 4 5; do
  grep -q '^ready ' "$log" && break
  kill -0 "$pid"
  sleep 1
done
VEIL_ADVERT=$(sed -n 's/^advert //p' "$log") VEIL_TEST_PIN=$(awk '/^ready /{print $2}' "$log") VEIL_NATIVE_TEST=1 VEIL_NEGATIVE_TEST=1 node test/chrome.js
wait "$pid"
trap - EXIT
! kill -0 "$pid" 2>/dev/null
grep -q "^relayed$" "$log"
count=$(grep -c '^confirmed$' "$log")
rm -f "$log"
test "$count" = 8
