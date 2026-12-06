# Local send admission and diagnostic evidence (2026-12-06)

Veil `f627894e` no longer emits a positive IPC send receipt when the
addressed local inbox did not accept the message or when the outgoing
transport is not available. The inbox admission result distinguishes
an unavailable/closed endpoint (`NO_ROUTE`, code 2) and a temporarily full
queue (`SERVER_BUSY`, code 12). It is obtained during the same queue
operation, rather than a preceding endpoint lookup. Successful acceptance
still means local/first-hop admission, not end-to-end message delivery.
Fire-and-forget clients continue to receive no success reply, but explicit
failures are forwarded by the SDK through its existing asynchronous events.

The generic AppIpcSendPayload encoder also now preserves the existing
`MY_OTHER_DEVICES` flag. It was decoded but not encoded; a self-addressed
sibling request using this encoder could be mistaken for local loopback.
The production SDK's specialized send-to-my-devices encoder already set
the flag explicitly. No new frame field or C ABI is introduced.

The Flutter SDK recognizes the existing send-failure event kind. Only
the exact two-byte code-only payload is interpreted; other layouts
(including historical 32-byte identifiers) are not decoded as codes.
In a diagnostic xVeil build, the primary chat connection has a
lifetime-bound observer of this event, sharing the existing native
event stream. The journal retains the numeric reason and aggregate
count; repeating the same reason is sampled and a changed reason is
retained immediately. It does not export message content or identifiers,
does not attribute the refusal to a particular message, and does not
change delivery/retry semantics. The observer is retired before native
client teardown and is absent in ordinary non-diagnostic builds.

Validation on macOS:
- Eleven focused Rust tests passed: IPC send encoding/decoding, normal local
  and relay sends, local unavailable/busy/recovered inbox, offline remote and
  sibling sends, and a real SDK/IPC send-refusal event followed by successful
  delivery after the receiver was registered.
- Twenty-one Flutter SDK type tests passed, including strict decoding of
  the code-only refusal event.
- Thirty-nine xVeil tests passed covering the diagnostic journal, native
  event observation, session-count isolation, and retirement of the
  refusal observer.

This iteration used local synthetic endpoints and test processes only;
it did not test mobile/Windows UI delivery or change any production
deployment.

## Long-running refusal diagnostics

Veil `38afadd0` replaces the address-indexed missing-endpoint warning
history with three fixed-size failure buckets (missing, full, closed).
Each bucket retains saturating exact aggregate counts and emits the first
warning immediately, then at most one warning per five seconds while
refusals continue. The warning explicitly labels its address as the latest
sample, not as the destination of every refusal in the aggregate. Both
ordinary admission and pre-delivery reservation use the same accounting,
including the existing exact full/closed metrics. External log and metric
sinks run after releasing the endpoint-registry mutex. Delivery outcomes,
queue capacity, retry policy and message bytes are unchanged.

Ten registry tests and six local IPC/routing/stream isolation tests passed,
including cadence and counter checks, unlocked metric callbacks, missing
and closed endpoint handling, full inbox recovery, and ordinary delivery
while another endpoint is idle. There was no production deployment.
