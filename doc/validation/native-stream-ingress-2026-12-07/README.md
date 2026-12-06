# Native direct-stream receive queue — 2026-12-07

The earlier app-level recovery fix restored a direct stream in about
0.16 seconds after abrupt closure, but the native origin of those
closures remained unknown.

## Native evidence

Added identifier-free reason logging to the actual bounded-queue /
source-admission branches in the SDK, dispatcher and IPC bridge. Built
fresh testnet FFI libraries for macOS and Android ARM64 in their existing
checkout-specific targets under `/private/tmp`, verified the selected
native artifacts, and updated only the isolated test apps.

A single 350 MiB screen-off transfer finished in 75.8 seconds with
correct SHA-256 and no recovery event. A concurrent bidirectional
128 MiB transfer on the same BlackView Android 11/Wi-Fi and macOS
stand reproduced two actual queue closures in Android logcat:

    12-07 00:12:30.912  W veilnode: veilclient::client: direct_stream_close cause=sdk_receive_queue_full
    12-07 00:12:31.499  W veilnode: veilclient::client: direct_stream_close cause=sdk_receive_queue_full

The Android receive file stopped at 2,621,440 bytes for approximately
25 seconds while the alternate route timed out; the other file
continued. Both eventually completed and matched the source. Send-to-
download times were 63.71 seconds Mac-to-Android and 95.86 seconds
Android-to-Mac. This is a real SDK receive-event saturation, not an OS
background-service or hash-integrity failure.

## Change

The SDK kept a bounded 256-event receive queue, with one slot consumed
per IPC fragment regardless of size. It now packs adjacent short wire
fragments into a pending batch of at most the existing normal 2 KiB
SDK frame size. A weak producer tail and a short shared lock ensure
that already consumed events cannot be resurrected; order and EOF
semantics are preserved. Normal 2 KiB frames do not enlarge their
allocation, and a larger legacy frame retains the existing single
event behavior. The queue slot cap is unchanged; there is no additional
pending queue, global asynchronous wait, or relaxation of close on
real backpressure.

Native reason logging records a static cause without peer identifiers,
addresses, stream IDs, paths or frame contents. No production
network configuration was changed.

## Native regression qualification

- Three new SDK tests exercise exact fragment packing within two
  bounded slots, ownership of a consumed tail and ordered close, and
  preservation of large legacy frames and empty/closed handling.
- All 64 SDK library tests passed with the testnet feature.
- Existing dispatcher backpressure/peer-close and IPC bridge
  backpressure/wire-close regression tests passed.

Evidence is in `/private/tmp/xveil-background-qa.HmD6cB/`,
`/private/tmp/xveil-final-android-qa.CkWNEF/` and
`/private/tmp/xveil-final-windows.PbV32N/`.

## Final physical verification

Rebuilt both native libraries from the changed checkout and verified
the Android APK included the fresh stripped ARM64 binary (hidden-volume
and media library bytes unchanged). The Mac app was ad-hoc signed and
opened its same isolated profile. Both applications were real testnet
nodes and exchanged a new text message after their cold opens.

Repeated the concurrent 128 MiB bidirectional scenario with fresh
random sources and the phone's display off throughout the transfers.
Mac-to-Android completed in 37.39 seconds; Android-to-Mac in 94.40
seconds. Both received files matched their corresponding sources.
There were zero native close-reason warnings and zero application
file route-recovery decisions on either endpoint during this run.
Both nodes were still ready at its end. The phone receive path
continued throughout instead of incurring the previous 25-second
stall. This is evidence for the reproduced queue-saturation defect;
it does not claim that all possible transport interruptions or
public-network throughput limits have been eliminated.

Both owned stand processes were stopped and verified absent. The
temporary per-app battery exemption and own debug forward were removed.
No release or push was performed.
