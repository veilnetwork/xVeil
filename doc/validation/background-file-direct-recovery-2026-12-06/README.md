# Background file delivery and productive direct-stream recovery — 2026-12-06

## Physical reproduction

Used a separate signed profile-mode BlackView BV6600Pro (Android 11)
test package, with the current Veil `5d336fe8` and hidden-volume
`580232b`. On macOS, used a separately named profile AOT stand built
from the same current source and the verified testnet native library.
The synthetic contact was accepted in both directions. No production
seeds or regular app data were changed.

The background mode was enabled through the test app and the real
Android per-app battery dialog. The Android foreground service was
confirmed active. The first 148 MiB download started with the display on;
after 20,709,376 bytes the display was switched off. The service and
native stack stayed ready. The file initially stopped at 52,953,088
bytes (202 verified 256 KiB pieces). The sender reported
`content stream credit truncated`; the receiver reported the native
stream write had closed. The fresh alternate/anonymous stream then
exhausted a 25-second connection deadline. A subsequent direct-session
attempt resumed at exactly that offset. Total download observation time
was 59.3 seconds, with the display still off; byte-for-byte comparison
against the original 155,189,248 bytes succeeded.

This establishes a recovery-delay defect, not proof of the low-level
cause of the original stream closure. It is also a local Wi-Fi,
USB-connected screen-off test, not a claim about deep Android Doze or
all OEM background policies.

## Change

Sequential and range pullers now allow an immediate fresh direct stream
after an abrupt read interruption that made verified progress. They
recheck the existing direct-connection policy; a timeout, a zero-progress
failure, or a short repeated reset retains the existing alternate-route
fallback. The recovery allowance can be rearmed only after two maximum
content-credit windows (4 MiB) of newly verified/saved data, avoiding
permanent degradation of a route that has since transferred a substantial
amount of the file. The existing resume cursor, integrity checks,
cancellation, source selection and attempt limits remain in force.
The diagnostic journal retains a numeric route decision, timeout flag,
and verified-byte count; no peer, content ID, path, or error string is
included in the new exported event.

## Regression evidence

- The six initial fault-injection cases on the old source reproduced four
  failures (productive sequential/range EOF immediately switched route);
  all six passed with the first correction, including consent revocation.
- The whole content-stream/credit suite passed 188 tests after the first
  correction; the automatic/durable download resume suite passed 173.
- The final rearm/diagnostic changes passed 14 focused tests: abrupt
  productive reset, repeated short reset, sustained second reset, revoked
  consent, stalled direct header/payload/range/compact offer and stalled
  policy, plus the identifier-free diagnostic retention test.
- Targeted Dart analysis found no issues.

The initial correction was packaged into the same isolated Android test
app, using the pinned, verified prebuilt native libraries. The app was
updated in place with the same signing certificate. With the display off,
the 350 MiB file was deliberately interrupted by killing the owned
macOS sender process after 112,984,064 bytes. Following its real process
relaunch and normal open-without-password flow, the file continued from
the retained offset and ultimately completed after 190.4 seconds with
matching SHA-256. The log confirmed the new productive-direct retry
branch, but also showed later abrupt resets following more than 100 MiB
of successful transfer. Because the first correction allowed only one
such recovery per holder, the later resets again spent alternate-route
deadlines; this motivated the 4 MiB rearm refinement above.

Evidence: `/private/tmp/xveil-background-qa.HmD6cB/` and
`/private/tmp/xveil-final-android-qa.CkWNEF/`, plus the local
`/private/tmp/xveil-productive-direct-*.log` and
`/private/tmp/xveil-background-*-regression.log` files.

## Final physical qualification

A fresh 350 MiB transfer with the final receiver build (rearm and
diagnostic retention) completed in 75.8 seconds on the same Wi-Fi link.
The display was off after the first 28,311,552 bytes and stayed off
through completion. No artificial interruption was applied in this
run, but three actual direct transport closures occurred. All three
reopened a permitted direct stream and resumed its verified cursor.
The interval from the recovery decision to the accepted new manifest
was respectively 0.152, 0.163, and 0.161 seconds; no 25-second alternate
connection timeout was incurred. The diagnostic report contained exactly
three `filePullRouteRecovery` events, all selecting direct reopen with
verified-byte counts of 4,456,448, 157,548,544 and 108,527,616. The
received 367,001,600 bytes matched the source SHA-256.

This demonstrates rapid app-level recovery of actual interruptions,
not elimination of the lower-layer closures themselves or a guaranteed
throughput on the public internet. The separate forced-process-death
run above included the sender outage and normal UI reopen, so its total
time is not an apples-to-apples throughput comparison with the final run.

Both owned test app processes exited. The temporary Android per-app
battery exemption and own debug forward were removed. The Windows
stand had been stopped when its foreground window was unavailable.
All test builds remained on testnet; no production release was made.
