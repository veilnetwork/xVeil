# Phone upload profile and native stream write progress — 2026-12-07

## Profile

The preceding native receive-queue correction prevented the reproduced
duplex interruption, but the BlackView BV6600Pro sent files more slowly
than it received them. On the same local Wi-Fi link a bounded 64 MiB
raw TCP measurement received 67,108,864 bytes from the phone in 2.820 s
(22.69 MiB/s); the reverse test was approximately 25.38 MiB/s (the
netcat receiver reported 104 trailing bytes missing, so that reverse
number is only a link-capacity observation, not an integrity test).
No public-network target, firewall rule or production node changed.

A fresh 64 MiB real direct-session attachment from the isolated
Android 11 stand to the Mac stand showed the following aggregate
diagnostic timings:

| Android state | Send-to-observed-complete | Source reads | Transport writes | Credit wait (part of writes) |
| --- | ---: | ---: | ---: | ---: |
| Screen on | 44.477 s | 0.780 s | 37.326 s | 4.638 s |
| Screen off | 48.706 s | 0.856 s | 40.194 s | 5.052 s |

The source file and the encrypted transport were not confused with the
raw TCP benchmark. The disk read was not the bottleneck; the direct
path spent most of its time awaiting transport writes. Fresh sources
and receiver output SHA-256 were checked in both cases.

The direct Dart write-progress worker partitioned each application
write into 2 KiB native calls, each entering the runtime, copying the
slice and taking the stream write lock again. A 64 MiB attachment
therefore crossed the FFI boundary about 32,768 times for this purpose
alone. Progress at this granularity is useful: the file sender's idle
timeout must observe actual local admission, rather than assuming that
a large call succeeded or reporting remote delivery.

## Change

Added an additive `veil_stream_write_progress` native entrypoint.
It holds the same writer lock and runtime invocation for a whole
application write and reports the cumulative accepted prefix after
each successful native AsyncWrite. The optional callback is synchronous
on the FFI caller's thread, never retained, and is not a delivery
acknowledgement. The Dart worker owns and closes its isolate-local
callable after the native call; only progress integers cross its
SendPort to the app isolate. The original symbol/fallback remains;
the anonymous path is unchanged. This reduces repeated FFI entry
without weakening the byte limits, write ordering, cancellation or
idle-progress semantics.

The generated C header, Rust contract hash and Dart contract hash were
regenerated together. The new native and Dart libraries must be
packaged as a matched ABI, not mixed with earlier bundles. The wire
protocol did not change.

## Regression and physical verification

- The native helper test checks exact increasing prefixes, failure
  after partial admission, write-zero and empty write; all five
  stream-sender-isolation native tests passed, including cancellation
  of blocked FFI halves.
- The Flutter worker regression runs both an ABI-matched legacy
  fixture without the optional symbol and one with the new callback
  symbol. It checks UI responsiveness, single native progress call,
  ordered bytes, partial failure and anonymous FIN behavior.
  Targeted Dart analysis and Rust formatting passed.
- Rebuilt and verified the signed Android QA package with the matching
  changed Dart AOT and fresh stripped native ARM64 binary. The Mac
  receiver used the preceding wire-compatible testnet build.

Repeated fresh, exact 64 MiB attachments:

| Android state | Send-to-observed-complete | Source reads | Transport writes | Credit wait |
| --- | ---: | ---: | ---: | ---: |
| Screen on | 23.471 s | 0.563 s | 18.632 s | 3.050 s |
| Screen off | 40.495 s | 0.950 s | 30.671 s | 4.964 s |

The elapsed observations include offer creation and up to four
seconds of polling granularity; transport work is independently timed.
Both receiver hashes matched. No native close warning was observed,
and the phone remained ready with zero recorded file-route recoveries. The actual callback
ran successfully on the Android AOT worker; all measurements used
Wi-Fi, a connected USB cable and the temporary per-app background
permission, not a claim about cellular service or deep Doze.

This improves the measured source bottleneck without claiming raw
link throughput for an encrypted overlay. The temporary test apps
were closed, the app-specific battery exemption and debug forward
were removed. No release or push was performed.

Evidence: `/private/tmp/xveil-background-qa.HmD6cB/upload-profile-results.json`,
`upload-progress-results.json`, `raw-lan-throughput.json` in the same
directory, and the native/Dart test logs in
`/private/tmp/xveil-final-windows.PbV32N/` and `/private/tmp/`.

## Matched macOS qualification

With xVeil `416b17705` and Veil `85486446`, rebuilt the macOS profile
AOT bundle from the updated Dart sources and the native release library
from the pinned Veil checkout (separate checkout-specific target,
strip disabled). Verified the generated header SHA-256, Dart ABI constant
and exported native ABI hash all equal
`819b487704aaafa8af802a9846c3da4fca15a58b710b3cebdb02e589a57a6a27`.
The signed stand contains the new progress entrypoint and passes strict
deep signature verification. Signed native SHA-256:
`aac8994eb76c6aacf8653f532251aa92b23ac80bd0f303e2b97e3ee54f777967`.
The AOT application launched to the normal locked profile screen
with the expected build version and without a reported startup error.
Interactive unlock was not performed because screen capture and
accessibility access were unavailable.

Using the exact signed bundle's native libraries, the current source
passed the actual mixed-identity native local-network scenario and all
content-stream and credit regressions: **191 tests passed** (2m43s).
This covers real node startup, messaging, file bytes, cold reopen and
port release, alongside loss/recovery, cancellation and credit bounds.
The test package configuration resolves Veil Flutter to the pinned
local submodule. The matched Android qualification above remains valid.

Windows matched-ABI qualification is pending authenticated access to
the test host; the earlier scratch known-hosts file was unavailable.
No SSH trust checks were disabled, and no Windows system disk or
production configuration was changed in this cycle. Both temporary
application processes were stopped and the Android debug forward removed.

Evidence: `/private/tmp/xveil-background-qa.HmD6cB/final-native-tests.log`,
`final-abi-mac.log`, `final-aot.log` and `final-sign.log` in the same
directory; native build log
`/private/tmp/xveil-final-windows.PbV32N/mac-final-progress-native-build.log`.
