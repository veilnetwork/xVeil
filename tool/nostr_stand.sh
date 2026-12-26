#!/usr/bin/env bash
# Run only against a disposable loopback relay. No public mailbox is used.
set -euo pipefail
export TMPDIR=/private/tmp/
if [[ $# -ge 4 && "$1" == --ng && "$2" == --auto && "$3" == --bundle ]]; then
  export VEIL_FFI_DYLIB="$4/Contents/Frameworks/libveilclient_ffi.dylib"
  export HIDDEN_VOLUME_FFI_DYLIB="$4/Contents/Frameworks/libhidden_volume_ffi.dylib"
fi
: "${VEIL_FFI_DYLIB:?Set VEIL_FFI_DYLIB to the matching embedded Veil library}"
: "${HIDDEN_VOLUME_FFI_DYLIB:?Set HIDDEN_VOLUME_FFI_DYLIB to the hidden-volume library}"
export XVEIL_HV_DYLIB="$HIDDEN_VOLUME_FFI_DYLIB"
image=scsibug/nostr-rs-relay@sha256:48d54c2d2781577cf3ed2951112f0953dc2c5e7c9d2ea20c64e8c0fa37d16e4d
relay=$(docker run --platform linux/amd64 --detach --rm --read-only \
  --tmpfs /usr/src/app/db:rw,uid=1000,gid=1000,size=64m \
  -p 127.0.0.1::8080 "$image")
cleanup() {
  docker rm -f "$relay" >/dev/null
}
trap cleanup EXIT
endpoint=$(docker port "$relay" 8080/tcp)
[[ "$endpoint" == 127.0.0.1:* ]]
export XVEIL_NOSTR_STAND_PORT="${endpoint##*:}"
curl --noproxy '*' -fsS --retry 10 --retry-all-errors --retry-delay 1 \
  --max-time 3 "http://$endpoint/" >/dev/null || { docker logs "$relay"; exit 1; }
runner=tool/yggdrasil_stand.py
if [[ "${1:-}" == --ng ]]; then
  runner=tool/yggdrasil_ng_stand.py
  shift
  case "${1:-}" in
    --auto) python3 -B "$runner" "$@"; exit ;;
    --cloud|--p2p|--call|--call-request|--call-handover|--room|--room-request|--file|--file-request|--file-resume|--yggdrasil) ;;
    *) echo "Select a two-node scenario after --ng" >&2; exit 2 ;;
  esac
fi
case "${1:-}" in
  --p2p|--call|--call-request|--call-handover|--room|--room-request|--file|--file-request|--file-resume)
    unset XV_NOSTR_FILE_RESUME XV_NOSTR_CALL_HANDOVER XV_NOSTR_REQUEST_ONLY XV_NOSTR_COLD_CALL XV_NOSTR_COLD_ROOM XV_NOSTR_COLD_FILE
    if [[ "$1" == *-request ]]; then export XV_NOSTR_REQUEST_ONLY=1; fi
    case "${1%-request}" in
      --call-handover) export XV_NOSTR_CALL_HANDOVER=1 XV_NOSTR_REQUEST_ONLY=1 XV_NOSTR_COLD_CALL=1 ;;
      --call) export XV_NOSTR_COLD_CALL=1 ;;
      --file-resume) export XV_NOSTR_FILE_RESUME=1 XV_NOSTR_REQUEST_ONLY=1 XV_NOSTR_COLD_FILE=1 ;;
      --file) export XV_NOSTR_COLD_FILE=1 ;;
      --room) export XV_NOSTR_COLD_ROOM=1 ;;
    esac
    shift
    python3 -B "$runner" --plain-name 'Nostr negotiates a direct Yggdrasil session' "$@"
    exit
    ;;
esac
if [[ "${1:-}" == --group-handover ]]; then
  [[ "$runner" == tool/yggdrasil_stand.py ]] || exit 2
  shift
  export XV_YGG_LONG_OUTAGE=0
  if [[ "${1:-}" == --long-outage ]]; then
    export XV_YGG_LONG_OUTAGE=1
    shift
  fi
  python3 -B "$runner" --plain-name 'group recovery through Nostr' "$@"
  exit
fi
if [[ "${1:-}" == --cloud ]]; then
  shift
  python3 -B "$runner" --plain-name 'cloud metadata via Nostr' "$@"
  exit
fi
if [[ "${1:-}" == --yggdrasil ]]; then
  shift
  export XV_YGG_NOSTR=1
  python3 -B "$runner" --plain-name 'offline chat survives profile reopen' "$@"
  exit
fi
flutter test --no-pub "$@" -r expanded test/nostr_mail_native_test.dart
