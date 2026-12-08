# Existing peer resolution investigation — 2026-12-07

## Evidence from 0.13.131

Both reports use xVeil 0.13.131 and Veil 0.11.63. The Windows report
contains 64 native send refusals; retained sampled rows include 32 instances
of code 3 (NO_E2E_KEY) and one code 2 (NO_ROUTE). It records no ordinary
transport receive events and no incoming call signals. The Android report
includes eleven native send refusals, nine ordinary transport receives and
no incoming call signals. The bounded ring has evictions; neither a sampled
row nor a refusal is a per-message delivery receipt. The two devices could
connect to overlay nodes. Their failure is therefore not established to be
in discovery of seed endpoints, WebRTC media or file throughput.

The supervised production-network reproduction with isolated test identities,
Poco on LTE and Windows 10, used the actual released native binaries.
Invitation, acceptance, bidirectional message delivery, incoming ringing
and matching-hash 1 MiB transfers succeeded. Both cold restarts and a
Wi-Fi-to-LTE change also recovered bidirectional messages and ringing.
There were occasional NO_ROUTE refusals, but no observed NO_E2E_KEY refusal.
No audio-quality claim is made. The stand applications were stopped after
the test. The original incident has not been reproduced.

## Source findings

* A NO_E2E_KEY refusal covered four branches: deliberately cached-only
  compatibility control, delegated-device seal unavailable, ordinary
  recipient key unavailable, and encryption failure (two call sites).
  A cached-only miss does not establish that fresh DHT resolution failed.
* Existing resolution obtains a verified identity document, instance registry
  and certificate. No result can mean unavailable or unverifiable records;
  an expired remembered certificate or authorization failure is also possible.
* Negative lookup caching starts at ten seconds and backs off to five minutes.
  A newly reachable peer need not be resolved immediately after a failed
  walk. Authentic unopenable feedback already invalidates the peer caches.
  This is a candidate explanation for delayed recovery, not proof of this
  incident.
* The chat and call-signaling IPC connections are distinct. The previous
  diagnostic observer subscribed only to the chat connection.

## Diagnostic changes

The local IPC error code and encryption/authorization behavior remain
unchanged. A separate versioned local event reports the refusal category
(code 1: cached control, 2: delegated-device seal, 3: ordinary recipient key,
4: encryption failure) and,
when available, cumulative resolver-lifetime counts (not per-send outcomes)
for unresolved documents, unresolved registries, unavailable verified
certificates, known expired remembered certificates, final authorization
refusals and suppressed negative-cache walks. Counts may include concurrent
lookups and some causes overlap. A document-stage failure does not prove its
record was absent; it can include rejection during verification/authorization.
The report keeps the two IPC sources separate and retains the latest sampled
evidence through normal ring eviction.

The additional payload contains only fixed categories and six bounded
integers; neither identity identifiers, keys, addresses nor message content.
No overlay protocol or network configuration changes. No release or seed
deployment as part of this investigation.

Next: if an existing-identity failure recurs on a diagnostic build with
these changes, compare both reports from the same run before altering
resolution/verification policy. Preserve the existing identities and
contacts; recreating them would remove the relevant state.

## Validation of the diagnostic changes

- All 84 resolver unit tests passed, including negative-cache suppression and
  invalidation, certificate expiry, freshness selection and authorization
  checkpoint behavior.
- The IPC regression test verifies that the original refusal remains intact
  and is followed by a separately decoded local diagnostic; the complete
  ratchet send test module also passes.
- The protocol encoding test and 53 Flutter SDK/journal/transport tests passed;
  targeted Flutter analysis reported no issues.

## Follow-up: certificate lifecycle on existing identities

Two additional resolver regressions passed with the original identity and
instance unchanged:

1. A valid certificate is remembered on disk. While the resolver is stopped
   the local DHT fixture receives a newer signed certificate. A fresh resolver
   selects the newer version rather than the remembered older one, and a
   second reopening of the certificate store confirms that the renewal was
   persisted.
2. An existing identity and registry are available, but the certificate is
   temporarily absent. The resolver records a certificate-stage miss, not a
   document miss. With the test's retry window set to zero, a newly available
   valid certificate is accepted by the next ordinary walk, which clears the
   miss. This test establishes eventual recovery, not the production retry
   latency or remote DHT replication.

The startup self-check used full resolution APIs but could select an already
available local record. Its former success/failure text treated that as proof
of remote visibility. It also compared only abbreviated key labels. The
updated diagnostic compares full public keys and labels the result as a local
consistency observation, explicitly leaving remote availability unverified.
It no longer logs the key fragments. No changes to acceptance, authorization,
replication policy or lookup retry timing were made.

The local publication adapter confirms queue admission, not remote storage.
Consequently the tests of valid local records and reconnect placement do not
establish that the affected production peer obtained the required records.
An incident-specific root cause is still unconfirmed.

Validation on the rebuilt source: 86 resolver tests, 49 certificate-store,
key-rotation, publication/topology and runtime reconnect tests, and 11
self-check/republish tests passed (146 in total). All were local isolated
tests; the runtime fixtures stopped their listeners and runtimes.

## Follow-up: independent network replica

Added a real TCP loopback test with independent runtime directories and three
ordinary identities: a core, publishing leaf and reading leaf. Built with no
builtin seeds; meeting points, PEX and NAT discovery were disabled for the
scenario, and only the test core was configured as a peer. No debug forced
republish, manually injected records, or shared publisher/reader DHT store.

The core received the publisher's document, instance registry and certificate
through normal startup publication. The publisher was fully stopped before the
reader started. The reader then joined the core, used the ordinary certificate
resolver to obtain the already-published device's certificate, and resolved
the identity's device family. The test checks all public key bytes and identity
and instance bindings against the core's retained certificate. The first
successful run logged a 17 ms device certificate walk on loopback, not a
production latency measurement.

This is a positive check of replication and resolution over a separate node
while the original publisher is offline. It does not prove that production
replicas have the latest certificate for Sergey's existing identity, nor
does it exercise a production long-lived identity or multiple remote
replicas. No production seed or application policy was changed.

The independent-core scenario passed twice on the same rebuilt binary, and
the 86 resolver tests passed again. All three runtimes stopped, and the test
process exited after each run.

## Detailed local stage diagnostics

The next diagnostic revision adds a separate bounded local IPC event
(`KEY_DIAGNOSTIC_DETAIL`, version 1), without changing the old send-refusal
event, overlay wire format or verification rules. The Flutter journal
records the event once on the primary IPC client (broadcast copies on the
signaling connection are ignored), retains the latest observation for each
stage through ordinary ring eviction, and exports only named numeric fields.

| Events | Values and meaning |
| --- | --- |
| `nativeKeyDocumentQuery`, `nativeKeyRegistryQuery`, `nativeKeyCertificateQuery` | selected live sessions, admitted queries, nonempty/empty replies, timeouts, closed waiters, and nonempty replies rejected by the query prefilter. Selected but not admitted means a local scheduling/admission failure; an empty reply differs from a timeout. |
| `nativeKeyDocumentSelection`, `nativeKeyRegistrySelection`, `nativeKeyCertificateSelection` | distinct candidate count, verified candidate count, older verified candidate count relative to the selected newest record. A local mirror can also supply a candidate; the selection alone is not proof of remote visibility. |
| `nativeKeyDocumentAuthorization` | whether a host checkpoint was pending and whether authorization completed. Reported when the immediate authorization check does not pass. |
| `nativeKeyCertificateRejection` | verification evaluation category: 1 decoding, 2 identity/device binding, 3 validity window, 4 signing key unavailable, 5 signature rejected, 6 unsupported/other. It may repeat across evaluations and does not imply all candidates failed. |
| `nativeKeyPublication` | live session count, success mask of local writes (1 document, 2 registry, 4 certificate), and whether the tracked bundle was offered to at least one / three live registrations. Queue admission is not a remote storage receipt. |

The previous aggregate lookup-failure counters and the original send refusal
remain useful alongside these observations. New events are stage-local, not
correlated to a specific sender, message, or destination; simultaneous
lookups can interleave. Only completed queries emit a summary (a cancelled
future does not). A record that was already in RAM can satisfy a lookup
without a network query event. The bus is bounded; observations before IPC
subscription, or lost during subscriber lag, cannot prove either success or
failure. Neither keys, content, addresses, path names nor stable peer or
message identifiers are exported. No production release or seed change.

Validation on final rebuilt source: 87 resolver tests (including the new
no-session/no-document detail assertion), the real independent-core scenario,
the first-session publication event assertion, and 10 republish tests passed.
All 55 Flutter journal, transport and SDK type tests passed; targeted analyzer
reported no issues. Total: 154 passing checks. Local runtime processes exited.

## Parallel follow-up: three independent hypotheses

Three read-only investigations compared the historical reports, the ordinary
delivery and mailbox path, and identity publication/reconnect behavior.
Source and report findings were reviewed before changing implementation.

* The four incident reports have no recorded message acknowledgements,
  P2P-bootstrap receives or incoming call signals. Occasional ordinary
  Android ingress coincides with re-driving pending sends; it is not proof of
  delivery. The Windows 0.13.131 code-3 samples end at about 92 s, long before
  the third call and later retries. The original observer did not cover the
  separate call-signaling IPC lane. Thus one early refusal cannot explain
  every later failed operation.
* Ordinary text retries alternate direct and identity/relay routes. A stale
  direct session alone is insufficient to account for every failure. The
  `transportReceived` journal event is after admission to app processing,
  not a raw socket/IPC reception counter.
* The mailbox was constructed only once per living app provider. A temporary
  IPC bind failure could leave offline delivery absent until provider
  recreation. The reconnect callback restarted an existing mailbox but could
  not create a missing one. This is a confirmed code defect, not proof of the
  incident's cause.
* Identity placement credited acceptance by the paced publication queue. That
  queue could later expire work, encounter a replaced registration, or fail
  to admit it to the session outbox. The tracker had no completion evidence
  and could stop repair retries. A later periodic DHT republish provides a
  backstop, but does not guarantee timely availability. This is a confirmed
  local reliability defect, not a demonstrated failed publication at any
  production seed.
* The identity-file polling path advances its remembered modification time
  even when reloading the local document fails. A temporary read failure could
  delay a successful reread until a later file change or restart. This is
  independently confirmed by source inspection; not exercised in the
  historical incident. It remains a separate follow-up.

### Multi-core ordinary renewal

Added a four-runtime TCP loopback test: two independent cores and two leaf
profiles. Both cores received the normal initial publication. The reader
resolved the identity through one core, then stopped. The publisher restarted
with the same identity and renewed its certificate through the other core.
Both were independently running and retained different legitimate versions.
With the publisher stopped, the reader restarted from its original profile,
joined both cores and selected the latest verified certificate. No artificial
record injection, forced debug publish, production traffic or policy changes.
The first test passed.

### Local recovery changes

The app now serializes mailbox construction retries with bounded backoff,
retires a late result if the provider has gone away, and explicitly releases
partially acquired IPC endpoints before retrying. The journal retains a
coarse mailbox build failure/success event without private identifiers.

Tracked local publication now retains a bounded completion receipt until the
paced worker hands a record to the live session outbox or reports a terminal
local failure. Pending work does not cause duplicate enqueues. Repair keeps
checking pending work and retries a failed placement through the existing
bounded lifecycle. A worker abort resolves outstanding receipts as cancelled.
This receipt is strictly local and is **not** proof of transmission or remote
persistence; trusted verification and wire behavior are unchanged.

Validation on final rebuilt source: 20 publisher/placement tests, 10 periodic
publication tests, 3 isolated network/reconnect tests (including the two-core
renewal scenario), 87 resolver tests and 10 paced-session replication tests
passed. The new placement regression verifies that a normal queued record
that expires during a paused executor is repaired, and that no duplicate is
enqueued while its completion is pending. Flutter passed 72 mailbox
recovery/journal tests and 176 delivery, retry, signal and admission tests;
targeted analysis was clean. This is 378 passing checks on final relevant
test groups. All isolated runtimes and test processes exited.

No production release or seed change. The incident itself remains unreproduced.

## Follow-up: independent delivery and publication review

Two rounds of three parallel read-only reviews separated the historical
evidence from reproducible local defects. No new report or production trace
was available to prove which defect affected this specific conversation.

* A transient read error no longer consumes the identity document's observed
  file revision. The next ordinary watcher poll retries it. A successful
  change goes through the full, tracked document/registry/certificate
  publication path; a document already installed by explicit reload must also
  be tracked if the task's previous snapshot is stale. The periodic task
  reads the accepted current identity snapshot instead of continuing to
  republish an older captured handle. Identity validation remains unchanged
  or stricter; publication receipts still describe local placement only.
* A failed reconnect enqueue previously started the full 15-minute cooldown
  even though there was no durable request. A slow enqueue could also keep
  the conversation pass busy. The revised flow starts cooldown only after
  actual admission, keeps one pending operation per contact across the
  logical wait timeout, and lets other conversations continue. Shutdown
  joins an already admitted durable write, but need not wait for an
  unadmitted preliminary read. Existing contact consent remains enforced.
* Added bounded diagnostic snapshots for ordinary, realtime and own-history
  inbound admissions, recording arrival, admission, coalescing, refusal,
  queue size, and settlement. Refusal distinguishes a closed queue, frame
  limit and lane/peer/stranger byte limits. Registration and unexpected Dart
  stream closure are separate from expected provider retirement. Values are
  aggregate counts, not peer identities or packet contents. The latest
  snapshot is for the observed queue instance (counters may reset on
  identity/service recreation); event counts count transitions, not frames.
  Settlement means the handler's Future finished, not successful delivery.
  Last registration/refusal/failure evidence is shared among the respective
  stream or lane categories; it is not a complete per-stream history.

Remaining observational gap: the native SDK's local delivery enqueue result
and IPC-reader termination are not yet reliably represented by these Dart
events. A reader that exits without ending its exported Dart stream can still
look like an idle receiver. A subsequent review needs to distinguish native
receipt, SDK enqueue, bridge delivery, and orderly/failed reader shutdown.
An ACK queue can also be delayed behind another contact's pending write; this
is not an explanation for the historical absence of transport ingress.
The old reports cannot distinguish these scenarios. Do not infer remote
delivery or a successful network connection solely from local handoff.

No changes to cryptographic validation, production seed configuration or
release artifacts were made.

Final follow-up validation: 122 native checks (11 republish unit checks,
one current-cell full-publication regression, three isolated network
publication/renewal checks, 20 placement and 87 resolution checks), plus
279 Flutter delivery, admission, stream, journal, retry and call-signal
checks, all passing. The current-cell regression compares the new signed
document and full registry bytes and verifies the accompanying certificate
using the normal verifier. Targeted Flutter analysis passed. No stand or
test processes remained running.

## Follow-up: native IPC receive lifecycle

The native SDK's datagram dispatcher previously discarded the outcome of
`try_send`. Its read loop also exited on IPC EOF/error without clearing the
endpoint transmitters retained by split app handles. The FFI receive task
could therefore stay parked in `recv()` even after the SDK reader had ended.

The corrected local lifecycle:

* Preserve bounded, nonblocking queue admission; count arrival, enqueue,
  full queue, closed receiver, missing endpoint, and malformed delivery
  separately. Blocking the reader on a full datagram queue would also block
  unrelated control replies, so queue refusal is still not a remote-delivery
  receipt. SDK counters saturate at u32::MAX and are cumulative within one
  connection; the main and realtime connection snapshots are distinct.
* The reader terminates on EOF, I/O/protocol failure, writer termination or
  explicit local stop. It releases bound datagram and incoming-stream
  senders, stream ingress, pending bind/open waiters and the event sender.
  Already admitted datagrams drain before receive EOF. New binds on the
  ended connection are refused. This is not transparent reconnection:
  a closed IPC connection needs a new transport owner.
* A compatible new receive registration (V3) sends an explicit terminal
  callback with null data pointers, never an empty datagram. Legacy V1/V2
  callback layouts remain unchanged. The terminal state is synchronized
  with registration and explicit close. Dart closes the stream after the
  preceding callbacks; explicit retirement stays distinct from unexpected
  source termination.
* The SDK retains the last cumulative snapshot through a watch channel.
  The FFI forwards a baseline, a coalesced update after activity (at most
  once per second) and a final snapshot outside the bounded ordinary event
  queue. This needs no idle polling, peer identifiers, payload bytes or
  network traffic. The ordinary event stream drains before its terminal
  notification. A late peer-count read cannot overwrite a closed IPC state.

Report fields `nativeChatReceiveStatus` and `nativeRealtimeReceiveStatus`
carry `code` (0 running, 1 EOF, 2 I/O, 3 protocol, 4 writer stopped,
5 local close), `sdkReceived`, `sdkEnqueued`, `sdkQueueFull`,
`sdkReceiverClosed`, `sdkEndpointMissing`, `sdkMalformed`.
Compare with the previous Dart inbound-admission snapshots; these counters
are connection aggregates, not exact correlations with individual endpoints
or messages. A recent active snapshot may lag by up to the coalescing
interval (plus callback scheduling); the final native snapshot is exact
after saturation. No production or on-wire peer behavior changed.

The new regression covers actual ordinary message receipt followed by
orderly shutdown of a local IPC server while two bound receivers remain
alive; both receivers, incoming stream and event subscriptions finish,
and a late bind fails. FFI tests verify admitted datagrams drain before one
explicit EOF, including a true zero-length datagram, and a final status
snapshot after a full ordinary event queue. A Dart FFI callback fixture
verifies stream completion and exactly-once buffer/handle ownership.
The historical Sergey reports did not have this evidence, so the link
between this defect and that incident is still unconfirmed.

Final IPC validation: 65 SDK unit checks, 194 FFI unit checks and 34
local IPC integration checks passed; 314 xVeil Flutter regression checks
and 28 Flutter SDK/type/ABI checks passed (635 total). Both targeted Dart
analysis runs were clean. The macOS ABI check used a freshly linked
arm64 library, with debug-symbol stripping disabled for the final link
because this host's stripped dylib was rejected by dyld with a misaligned
LINKEDIT string pool. The new V3 symbol and generated ABI hash were
verified against that library. No installation, production probes,
or seed changes; all test processes exited.

### Follow-up: local IPC lifecycle and degraded delivery

The next pass addresses the independently owned receive lanes (chat, call
signaling, mailbox, files, sibling inbox, media and capabilities). An overlay
peer count is not proof that any of these local channels are still usable.

* SDK receive termination retires all pending RPCs and stream admissions,
  marks the writer closed and distinguishes interrupted reliable reads from
  normal stream EOF. Reader-side stream cleanup does not wait for a full
  writer queue. Cancelled stream opens and repeat endpoint close are retired
  without leaving an orphan or closing a replacement binding.
* FFI closes admitted app operations before acquiring their sender lock.
  The Dart app close runs on a worker isolate; unexpected receive EOF and
  broadcast lag are explicit. Rejected datagrams no longer require a copy.
* Registry and daemon delivery refusals have separate cumulative counters.
  A lost reliable frame terminates the affected IPC connection rather than
  letting a truncated stream appear healthy. The existing idle timeout
  announces its reason before closing. Queue, authorization and resource
  limits are unchanged.
* xVeil marks the affected lane, clears stale primary peer state, stops
  retrying a permanently closed accept/registration handle and retires
  interrupted shared-folder member hosts before bounded re-registration.
  A direct file-stream capacity refusal selects the existing fallback; it
  is not a reason to reset the quota or media policy.
* The network settings show the affected lanes and closure reason even
  when the node still reports peers. A confirmed terminal essential lane
  schedules one recovery attempt for the current stack with a cooldown;
  all-online rosters and live calls are excluded. The explicit confirmed
  recovery action remains available for other cases. This isn't a promise
  that all failures transparently reconnect.

Diagnostics add SDK event lag, separate native and daemon receive counters
and explicit idle/reliable-delivery terminal reasons. They contain aggregate
counts rather than message contents, addresses or peer keys. The historical
reports still cannot establish that the actual incident on Sergey's PC
was caused by any one of these defects.

Validation for this follow-up: 553 native unit checks passed (3 pre-existing
ignored), 34 local SDK integration checks passed, 387 targeted application
Flutter checks passed; the 61-check cloud/recovery rerun passed with two new
recovery-policy checks and an expanded shared-folder regression. The freshly
linked macOS SDK passed 40 Dart SDK/type/ABI/worker checks. Targeted Dart
analysis was clean in both projects. Five offline release-candidate checks
and workflow syntax validation passed. No production changes or stand app
instances were needed for these checks.

## 2026-12-08: reports from RC 0.13.131+150.rc.47823199297

Both reports name Veil 3a6e01d and the expected diagnostic RC. The
Android and Windows reports respectively count 99/107 locally completed
call-signal sends, 44/40 native signaling refusals, no received call signals,
2/0 ordinary transport receives and no application message acknowledgements.
Each outgoing call timed out after 75 s. Mailbox SDK counters reached 69/20
arrivals, all admitted, and neither report recorded an SDK terminal event,
queue saturation or daemon delivery refusal. The main receive snapshots
remain their startup baselines; absence of a sampled event alone is not
proof of a continuously healthy channel. All retained code-5 signaling
refusals are the native NO_SESSION result. This result covers no admitted
direct destination, including no active session, a filtered device or an
unsuccessful session queue admission; the code alone does not distinguish
those cases. Parallel non-onion relay submissions also failed to produce an
application-level receipt.

No NO_E2E_KEY refusal is recorded in either report. Document queries
often return empty while the selected verified document can be local;
registry and certificate queries return values and verification succeeds.
The event stream is aggregate and cannot establish the exact recipient
device or certificate for a particular send. This narrows the investigation
but does not exclude every possible stale-routing or credential problem.

### Diagnostic gaps confirmed from source

1. The Dart send-success observation precedes actual delivery. SDK sends
   without a receipt waiter can complete when local IPC accepts their frame.
   The native per-device family selection already tracks eligible
   certificates, missing relay candidates, sealed envelopes and first-hop
   queue admission in transient local timing evidence, but the report did
   not carry those observations.
2. On an intermediate node, successful forwarding may mean admission to
   an outbox or the existing bounded route-discovery hold (not an onward
   receipt). A rejected forwarding attempt is not exported to the app.
3. At the final node, TTL filtering, ratchet opening and local app endpoint
   admission precede the previously added SDK counters. An unknown app
   endpoint has no registration watch that could report its failure. Empty
   SDK receive counters therefore do not distinguish no arrival from these
   earlier outcomes.

The new local event exports 20 saturating node-lifetime counters in a
versioned fixed layout: completed family-resolution/seal/admission evidence,
ordinary relay admission attempts at the final source send loop, Forward
arrivals and TTL expirations, terminal delivery entry/open refusal/app
admission, missing/full/closed registry endpoint, intermediate relay
admission/refusal, and terminal reservation deferrals. The open-refused
counter includes local opening-policy refusal as well as unsuccessful
decryption. Counters cover separate stages and may overlap, e.g. a terminal
app refusal and a missing endpoint; do not sum them as disjoint losses.
They are not per-message correlations, and a terminal entry can be a
duplicate or a reassembled envelope. The ordinary first-hop counters do
not cover every alternative transport or chunk path. A successful relay
admission includes the bounded hold and is not a remote receipt.

Snapshots reuse the existing 15-second suspension-watch tick and are
published only when changed. They carry no addressing, payloads, private
keys, or stable correlation identifiers, are local IPC events only, and
do not renew the IPC idle deadline. The Dart journal observes one copy
on the primary client and preserves the latest sampled evidence. A
missing snapshot (e.g. report exported before the first changed tick)
is unknown, not zero; wait at least 15–20 s after the last test action
before collecting both reports. No routing, authorization, encryption,
retry policy, or production seed change.

Validation: 2,367 native tests passed (registry, dispatcher, IPC, runtime and
protocol); 14 pre-existing ignores. One pre-existing source-structure test,
`the_deferred_boot_marks_its_identity_as_a_placeholder`, fails because the
unchanged embedded wrapper calls the intermediate log-aware wrapper rather
than the shared helper directly. Confirmed the same structure in the parent
commit; explicitly excluded that one test in the final rerun. No production
boot behavior or that test was changed. The ordinary registry-refusal,
authenticated terminal-delivery, family-admission and fixed wire-layout
tests assert the new counters. All 25 targeted application tests and 23
SDK type tests passed; both targeted Dart analysis runs were clean.

## 2026-12-08: second RC, confirmed terminal open refusals

Sergey's RC 48001657660 reports (18: Windows, 19: Android) contain the
new stage snapshots. At the last retained native snapshot, Windows
resolved 88 family certificates, sealed 88 device payloads, had 230
source queue admissions, zero reported family source refusals/timeouts,
113 Forward arrivals, 63 terminal entries and 53 terminal open refusals,
with zero terminal app admissions and zero missing/full/closed endpoint
observations. Android resolved/sealed 107 device payloads, had 262 source
queue admissions, and reported zero Forward arrivals in the sampled
path. Android had two ordinary app-level receives (the counters are
independent and do not cover every transport). Both retained successful
key-resolution evidence. The Windows outgoing call was locally cancelled;
the Android outgoing call timed out. These counts are independent
node-lifetime totals, not one-to-one message correlations.

This establishes an actual terminal opening failure on Windows, upstream
of the SDK receive queue; it does not identify an exact cryptographic
error or prove that every arriving frame came from the phone. The
asymmetric absence of Forward arrivals on Android is independently
unresolved. In particular, successful source admission is not proof of
wire transmission or delivery by a relay.

### Recovery changes

A source review found two ordinary unreplied-initialization cases that
could keep a peer from establishing a conversation. An outgoing root
still attaching its initial prologue could survive selection of a
different verified recipient key, even though the prologue was built
with the earlier key. Also, the sending position of an unanswered root
could move beyond the fresh recipient's existing linear skip window,
including through normal durable sending-floor recovery. Both now
restart the still-unanswered initiator root using the verified current
certificate. Only a root with a pending prologue, no received evidence
and no crossed auxiliary root qualifies; established sessions retain
their existing continuity rules. Regular certificate/key verification,
replay rejection, recipient binding, skip limits and host publication
floors remain unchanged. New ciphertext still cannot leave the host
before the new root's sending floor is durably authorized. The durable
application outbox remains untouched.

Signed relayed recovery feedback formerly tried only the inbound session.
If that local admission fails, it now tries at most one already-live
known alternate route, without an extra signature, discovery work or an
additional accepted duplicate. The existing feedback rate limits,
signature/recipient verification, authorization/replay checks and
per-device reset scope are unchanged. This does not guarantee an onward
route when the original admission succeeds.

An additional fixed local event exports 24 bounded counters distinguishing
relayed ratchet-open outcomes (missing state, wrong instance, sender-key
change, authentication refusal, unavailable message key, skip limit,
prologue refusal, and the existing admission policy) and signed recovery
feedback attempt, signing, admission, arrival, verification, application,
and forgotten-chain counts. Nested prologue errors deliberately overlap
the broader prologue-refusal count. Snapshots reuse the 15-second local
tick and do not extend the IPC idle timeout. No identifiers, payloads,
secrets or remote diagnostics. The actual Sergey failure has not yet been
reproduced or assigned to one of these specific reasons.

Final validation: 2,514 native tests passed across application registry,
dispatcher, E2E, IPC, node runtime and protocol, including the new
verified-key-change and durable-floor initialization tests, the signed
feedback alternate-route test, and fixed diagnostic encoding. The same
14 pre-existing ignored tests and one previously documented stale
source-structure test were excluded from the passing result. Flutter
passed the 25 targeted transport/diagnostic tests, the 56-test diagnostic
and persistence group, and 47 additional reservation/forget tests.
Both targeted Dart analysis runs were clean. These tests exercise local
ordinary recovery; no production seed change or release was made.
