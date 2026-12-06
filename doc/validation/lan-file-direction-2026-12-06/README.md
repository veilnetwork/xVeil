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

## Local IPC flight experiment and bounded negotiation

The Windows sender's source-admission window was isolated in a separate
worktree based on Veil `6ec6a078`. Only the implicit IPC credit constant was
changed in that experimental binary. Each run used the same Mac receiver,
the same 2 KiB SDK frame/payload granularity, the same Dart profile build
(`4d922bc61`), and a fresh synthetic file. The Mac peer kept its original
8 KiB local IPC credit. No peer protocol or relay setting changed.

| Windows → Mac, 64 MiB | Download wall (s) | Payload Mbit/s | SHA-256 |
| --- | ---: | ---: | --- |
| 8 KiB baseline | 36.613 | 14.66 | match |
| 32 KiB experiment | 14.021 | 38.29 | match |
| 64 KiB experiment | 10.656 | 50.38 | match |
| 64 KiB negotiated (`4e95825c`) | 10.377 | 51.74 | match |

The trial shows a substantial local admission bottleneck; neither experimental
implicit limit was merged. Veil `4e95825c` instead requests an explicit
bounded local credit offer on Windows. Both endpoints of IPC use the
negotiated amount. The legacy 8 KiB remains when either side has not opted in,
the extension is absent/unrecognized, or the node has no available wide
reservation. There is no change to network framing or to the C ABI.
The optional eight-byte HELLO_OK suffix follows the optional P-Net
authority trailer. Wide grants are capped at eight simultaneous IPC
connections per node process; each stream and connection retains the
existing independent admission and retirement rules. The maximum additional
accounted admission capacity is 112 MiB process-wide, not an eager allocation.

Twenty distinct focused Rust tests passed (negotiation and optional-trailer
compatibility; actual Unix IPC handshake, reservation and fallback;
SDK credit exhaustion/refund/close and frame size; independent remote
stream admission and lifecycle). The Windows GNU stand DLL was rebuilt from
the negotiated sources; the local and installed DLL SHA-256 matched.
The real Mac peer remained on `6ec6a078`, demonstrating that the change
does not require a peer/network upgrade for the file transfer itself.

The final real Windows 11 → macOS transfer of **350,000,000 bytes** took
**54.557 s** (51.32 Mbit/s, matching SHA-256). The two runs accounted for
417,108,864 direct-session payload bytes on the sender and receiver, with
no anonymous-stream payload. Two synthetic chat messages sent concurrently
with the 350 MB file were observed in the other endpoint's incoming
history in 0.333 s (Windows → Mac) and 0.067 s (Mac → Windows).
This is evidence for ordinary message responsiveness, not for concurrent
audio/video quality. The 64 MiB run excludes the concurrent text check.

The negotiated 64 MiB sender recorded 9.967 s transport writes, 0.498 s
application credit waits and 0.097 s source reads. The remaining directional
gap is still significant compared with the earlier 150 Mbit/s Mac → Windows
measurement and the historical raw LAN result. The next measurement should
isolate the remaining native local-write cycle rather than simply increasing
the queue again; there is no evidence that removing flow control would be
safe or useful.

Both test identities were locked, both stand processes and debug listeners
were verified stopped, and the three private relay processes and loopback
forwarding were stopped. Windows files were under the dedicated Y: stand
directory. No public seed, production release or personal profile was changed.

## Dart progress-call granularity after local credit negotiation

A separate Windows profile build changed only the native progress-call
granularity from 2 KiB to 16 KiB, keeping the negotiated 64 KiB local
admission window and the same 2 KiB SDK wire frame limit. The Mac receiver
and both native libraries were unchanged. The same 64 MiB transfer took
**10.484 s** (51.21 Mbit/s, matching SHA-256), versus 10.377 s with the
original 2 KiB progress calls. The sender recorded 10.064 s transport
writes, 0.546 s application credit waits and 0.091 s source reads. The
source carrier remained under-fed: all 64 actor slots free in each of
39 samples, max actor/record buffer 2,138 bytes, 34,101 completed records,
0.581 s total record write/flush time.

The coarse progress-call setting was **not merged**: this run showed no
material improvement, and coarser progress would make the idle watchdog
less informative for genuinely slow connections. The Windows source and
stand app were restored and the original app hash verified. Both stand
apps, the listeners, and private relay island were stopped. The next
controlled comparison can isolate actual named-pipe writes; the existing
SDK drains adjacent queued frames but currently submits each to the pipe
separately. Do not change the network frame size or add a timer to fill a
local batch.

## Windows IPC write coalescing

A second isolated native experiment kept the 64 KiB negotiated local
credit and the original 2 KiB Dart progress and native frame settings.
Only adjacent already-queued, deadline-free reliable STREAM_DATA frames
were coalesced into one Windows IPC write. The 64 MiB file took **6.661 s**
(80.60 Mbit/s, matching SHA-256), versus 10.377 s without coalescing.
The actual network record writer still had all 64 actor slots free in
each of 24 samples and recorded 0.539 s total write/flush time over
34,498 records. The source-side limit was not network saturation.

Veil `ce3ac6b5` retains this local optimization on Windows only.
The existing drain cap of 16 frames remains; the batch is at most
64 KiB. There is no additional queue, timer, negotiated network
capability or wire format. Control and deadline-bearing frames are
barriers, not coalesced; one partial I/O failure or timeout retires the
connection instead of replaying an uncertain suffix. The earlier
diagnostic trace semantics are unchanged for ordinary and real-time
send frames. Eighteen focused SDK writer tests passed, including four
new tests for exact write boundaries/FIFO/expiration, prompt single
frame dispatch, partial failure, and stalled batches.

A real **350 MB** Windows 11 → Mac transfer with the final native DLL
from the main checkout took **36.269 s** (77.20 Mbit/s) against 54.557 s
before coalescing, with matching SHA-256 and exact direct-session
sender/receiver payload counters. The two ordinary chat messages
sent during that transfer arrived in 0.342 s and 0.304 s. The 350 MB
run measured 34.415 s sender transport writes, 5.752 s application
credit waits (included in the write time), 0.802 s source reads and
0.625 s receiver destination writes. The carrier's remaining queue
was small (at most 2,138 bytes, 63–64 of 64 slots free in 53 samples).
Record writes/flushes accounted for 3.153 s over 180,719 records.
This still leaves a directional performance gap, but it is no longer
explained by the coarse Dart progress-call granularity or a persistently
full network queue. Do not relax the credit or realtime deadlines to
address the remaining gap.

All stand apps and listeners were verified stopped; the private
relay island and loopback forwarding stopped. The original Dart app
was restored and its SHA-256 verified; the final Windows stand DLL
matched the new library built from the source checkout. No public
release, seed or personal profile was modified.

## Bounded server writes and small reply coalescing

The SDK writer already had a terminal write deadline, but writes in the IPC
server's reply/delivery/credit paths did not. A local consumer that stopped
draining its socket could therefore retain that connection and outstanding
work beyond the outer idle timer. Veil `87cf0b98` applies one 30-second
deadline to each complete server write (including HELLO responses, queued
encoded deliveries, inline handler replies and immediate credits).
A timeout/error retires that connection through the existing cleanup guards;
a possibly partially written frame is not retried. The existing byte budget
and on-wire message shapes are unchanged.

The same change sends short header/body replies, including individual
stream credits, as one bounded stack-buffer write; large frames retain
their two-part write under one deadline. This eliminates another unnecessary
Windows Named Pipe completion without introducing a buffering timer.

Sixteen distinct focused tests passed: four new frame-I/O tests (exact short
and large bytes, partial write timeout, and one deadline across both parts);
nine existing handshake, credit, media delivery, independent stream and
cleanup tests; the existing open/data/close test run serially; and two old
local send tests restored to the normal suite. The latter had awaited
positive ACKs while explicitly setting `require_ack=false`, a stale
expectation rather than a Unix socket timing problem. The corrected delivery
test now checks both acknowledged and fire-and-forget local messages.

With the new Windows native library and unchanged Mac peer, a real 350 MB
Windows → Mac transfer completed in **27.224 s** (102.85 Mbit/s), versus
36.269 s before the change. A reverse 64 MiB transfer completed in **3.306 s**
(162.37 Mbit/s). Both destination hashes matched and native aggregate payload
counters accounted for exactly 350,000,000 and 67,108,864 session bytes.
Two simultaneous ordinary messages arrived during the 350 MB transfer in
0.290 s and 0.060 s. The trace for the Windows sender kept all 64 actor slots
free in the 93 sampled rows across the two directions; sender application
credit waits now account for a larger fraction of total transfer time.

Stands, listeners and private relays were verified stopped. Only the
dedicated Y: Windows test directory was used. No production deployment or
user profile was modified.
