# Directional LAN file-transfer profiling (2026-12-06)

## Scope and provenance

- xVeil baseline: `4bdf02cfa` (profile build, aggregate file diagnostics and final-credit shutdown fix).
- Both embedded Veil libraries: `3faf7efe`. The Windows GNU stand library was built in the release profile with LTO disabled; these measurements are not a qualification of a production Windows binary.
- Three isolated loopback relays: Veil `7c18e9c2`, built with empty seeds allowed. Public discovery disabled for both test identities; Windows reaches the private relays over loopback forwarding. The file payloads use a direct session, not those relay connections.
- The raw LAN TCP measurements from the earlier stand pass were approximately 588/543 Mbit/s. They are historical comparison points, not simultaneous capacity measurements.
- Each run sent a distinct synthetic 64 MiB file to a new destination. Both directions had an admitted P2P peer. SHA-256 of every received file matched its source.

## Results

Times are seconds. Transport-read and transport-write times sum completed operations; they are not independent wall-time stages. Credit-wait time is included in sender transport-write time. Transport read bytes also include the protocol prefix and manifest.

| Direction | Payload Mbit/s | Download wall time | Sender source read | Sender transport write | Sender credit wait | Receiver transport read | Receiver read calls | Receiver destination write |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| macOS → Windows, baseline | 150.18 | 3.575 | 0.033 | 3.221 | 1.803 | 2.886 | 4,295 | 0.138 |
| Windows → macOS, baseline | 12.64 | 42.464 | 0.087 | 42.091 | 0.494 | 41.391 | 12,568 | 0.177 |
| Windows → macOS, 8 KiB progress experiment | 14.33 | 37.465 | 0.085 | 37.101 | 0.435 | 36.422 | 11,346 | 0.147 |

All three sender reports account for exactly 67,108,864 session payload bytes and no anonymous-stream payload. Each has 1,025 credit-read operations. In the reverse direction, the Mac log records direct-session opens in 7 ms (baseline) and 3 ms (experiment). The Mac remained running across the measurements; its log contains one initial network observation and no forced reconnect.

## Interpretation and next measurement

The reverse-direction slowdown remains after the stream identifier ownership and false handover fixes. Source reads, destination writes and application credit waits cannot account for it: credit waits are approximately 1.17% of the sender's measured write time in both reverse runs. The receiver waits for bytes during most of the transfer.

The isolated trial increased Dart native progress-call granularity from 2 KiB to 8 KiB on the Windows sender only, retaining native 2 KiB wire framing, flow control and all protocol settings. It reduced this run by about 12%, but did not close the directional gap. One run per setting cannot establish the size of an improvement; this experiment was **not merged**. The stand source file and baseline app binary were restored.

The next useful measurement is the Windows native admission/carrier path: distinguish SDK-to-node credit latency, reliable source admission, and the carrier's drain/transport progress. The native trace toggle succeeded on the stand, but no Windows node log file appeared during deferred node startup; investigate the logging sink before depending on that trace. Do not infer a specific native bottleneck from these data alone.

The test apps were locked and stopped, their debug listeners closed, and the temporary relay island and loopback forwarding stopped. No public seed or production deployment was modified.

## Diagnostic sink follow-up

Veil `25c3181b` selects the opt-in file sink at deferred startup; the old
entry point remains available and the ordinary distribution path supplies no
file. The applied configuration alone could not replace the live logger.
Unopenable diagnostic files fall back to the console instead of preventing
the identity from opening.

The native startup test passed on macOS and on the actual Windows 11 stand
(authenticated loopback admin health, file records at start/stop, and fallback
when the log directory is missing). The native promotion test also passed on
macOS, as did the Dart/FFI long-endpoint test with the newly built library
(`node.start` and `node.reload` in the same file). Compiled Dart AOT probes
confirmed logging absent by default and present only with the explicit
release-log define. The native diagnostic file is now available for the next
Windows sender profiling run; no subsequent throughput result is claimed here.

## Native carrier measurements

With the diagnostic sink fixed (Veil `25c3181b`), the same private stand
transferred another 64 MiB Windows → macOS in 35.855 s (matching SHA-256).
The Windows trace contained local reliable-source admission, but only one
local-reliable-pressure event (at channel establishment), and no generic
`reliable_state` samples. The active file carrier was an auxiliary App
record channel, not the generic reliable child sampled by that trace.

Veil `6ec6a078` adds capped, opt-in per-carrier queue/record measurements
without retaining any additional transport owner or changing flow control.
The record tests check exact completed bytes and that partial writes are
not reported as complete; the auxiliary carrier tests check independent
sampling, cadence and retirement.

A further real 64 MiB Windows → macOS run with that revision took **36.613 s**
and matched SHA-256. The receiver and sender recorded the entire payload
as a direct session. Windows sender times were:

- source read: 0.118 s;
- application credit wait: 0.564 s;
- transport write: 36.176 s;
- actual auxiliary record write + flush: **1.004 s** accumulated over
  55,869 completed records (72,153,603 record bytes including framing).

In 52 samples of the sender's actual carrier, the actor and record buffers
never exceeded 1,626 bytes; all 64 actor queue slots were available in each
sample. The receiver reported the corresponding 55,869 records and exact
record-byte total. This rules out a persistently saturated record writer
as the dominant delay in this run. It does not establish that the network
has zero loss or that every individual send is fast.

The next controlled experiment should isolate the SDK-to-node IPC admission
path. The existing local credit is 8 KiB including a charge per frame, and
the SDK can emit a partial 2 KiB frame when the remaining credit is smaller.
The measured average record length is about 1,291 bytes. Determine whether
less fragmentation and/or a wider **negotiated local** credit flight feed
the already mostly-idle carrier better; do not change the peer wire frame
budget or remove flow control. A larger local credit value must not silently
break interoperability with a separately installed older SDK/daemon pair.
