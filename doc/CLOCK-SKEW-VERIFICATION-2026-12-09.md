# Clock dependency baseline — 2026-12-09

[Русский](CLOCK-SKEW-VERIFICATION-2026-12-09-RU.md)

**Implementation check · 2026-12-20**

Read the [archive](https://github.com/veilnetwork/xVeil/blob/main/doc/CLOCK-SKEW-VERIFICATION-2026-12-09.md#historical-verification-log) as dated experiments.
The first baseline predates the call freshness change. For deployment use
[certificate validity and replica leases](PUBLICATION-TIME-OPERATIONS.md).
The older witness experiments also cover standalone configurations.

## Local intervals, suspend and restart

[Elapsed time](../lib/core/elapsed_clock.dart) measures local intervals.
[Continuous uptime](../lib/core/continuous_elapsed_clock.dart) includes
suspend where supported. Its origin is opaque and must never be serialized
as UTC. Failure to read it does not license a silent fallback to wall time.
[Boot-relative deadlines](../lib/core/boot_session_clock.dart) bind the
persisted upper bound to the same boot and grant, including calendar expiry.
On Android a platform fallback pairs a boot counter with an installation nonce
when the boot UUID is inaccessible.

[Local presentation](../lib/core/local_showing_clock.dart) projects persisted
display dates into elapsed starts once per process. A future date proves
no elapsed time. The [calendar guard](../lib/core/delegation_calendar_guard.dart)
records profile-local observations across identity changes. A local
observation supplies neither a signing credential nor trusted UTC.

## Calls, chats and file transfers

The original stand used offsets in both directions from two minutes to
3,650 days. It recorded 28 skewed offers that failed to ring. The current
[call suite](../test/call_service_test.dart) expects live confirmation to
allow a genuine offer despite skew. It also checks cancellation during the
challenge, replay after completion, active media and silence after a clock
correction. See the [media handoff](CALLS-MEDIA-HANDOFF.md) for the tested set.

The historical text, avatar and 400,000-byte file cases used injected
application clocks. Their results concern one-time delivery, revision order,
byte equality and interrupted transfer recovery. Network availability,
filesystem dates and relay lifetime checks must be verified separately.
For cross-device changes check the target conversation and revision,
the signed journal and the result after restart. A corrected calendar alone
cannot resolve concurrent edits.

## Publication, discovery and credentials

Ordinary publication checks holder-specific challenges, grants and
acknowledgements. The earlier applicable expiry limits the operation.
Evidence from one replica cannot renew a device delegation or establish
another replica's time. A standalone verifier follows its own witness policy.
Discovery yielding no routes is no evidence of clock accuracy. The December
experiments observed both successful and empty discovery attempts.
Simulated signed dates cannot establish TLS or UDP reachability on a real link.

## Reproduction and limits

The following Bash selection passed 55 tests and skipped 2 on 2026-12-20.
It exercises local and boot-relative time, notification and history limits,
presentation, publication verification and persistence of calendar observations.

```sh
TMPDIR=/private/tmp/ flutter test --no-pub --reporter expanded test/{boot_session_clock,continuous_elapsed_clock,elapsed_clock,local_history_retention_clock,local_notification_clock,local_showing_clock,publication_verification_clock,delegation_calendar_persistence}_test.dart
```

The tests did not alter a system clock or re-run the archived physical
Android, Windows, Linux or macOS network experiments. For a live comparison,
record both the initial skew and the correction, distinguish process restart
from a new boot and verify each delivery, expiry and recovery independently.

## Historical verification log

Scope: xVeil 61c0be2f8, Veil 117554bc. No production behavior changes,
no system clock or network configuration changes. All new tests use ordinary
calls, messages and local profile operations with controlled or previously
saved time values. The Flutter stand uses two in-process application services
and test transports, not actual Android/Windows networking or media devices.

## Reproduce

From the xVeil root:

```sh
TMPDIR=/private/tmp/ flutter test --no-pub \
  test/call_service_test.dart test/messaging_outbox_test.dart \
  test/profile_avatar_test.dart test/download_auto_resume_test.dart \
  --name 'clock stand'
```

The wider time-related regression selection is:

```sh
TMPDIR=/private/tmp/ flutter test --no-pub \
  test/messaging_outbox_test.dart test/messaging_mailbox_stash_test.dart \
  test/download_auto_resume_test.dart test/profile_avatar_test.dart \
  test/profile_avatar_exchange_test.dart test/concurrent_message_edits_test.dart \
  test/device_sync_test.dart test/device_sync_brick4_test.dart \
  test/cloud_service_test.dart test/group_service_test.dart \
  test/disappearing_messages_test.dart test/space_post_test.dart \
  test/call_service_test.dart \
  --name 'clock stand|wall clock|wall-clock|clock-skew|clock skew|tolerated skew|higher edit revision|past-skewed'
```

Additional adjacent baseline:

```sh
TMPDIR=/private/tmp/ flutter test --no-pub \
  test/device_delegation_renewal_test.dart test/delegation_notice_test.dart \
  test/bootstrap_peers_test.dart test/relay_key_cache_test.dart \
  test/profile_avatar_exchange_test.dart test/call_log_convergence_test.dart \
  test/folder_sync_engine_test.dart
```

## Measured baseline

The shared matrix in `test/support/clock_stand_cases.dart` covers both signed
offsets of 2 minutes, 1 hour, 1 day, 1 year and 10 years; the earlier 5-minute
and 30-minute regressions are retained. Years here are elapsed durations of
365 and 3650 days, not calendar-date operations.

| Ordinary operation | Clock offset | Current outcome |
|---|---|---|
| Fresh audio and video offers via actual CallService.placeCall and receiving CallService | 0 | Both ring (2 cases) |
| Fresh audio and video offers | All 14 signed offsets | None ring (28 cases) |
| Ordinary text after sender wall-clock correction | All 14 signed offsets | Received once and delivery acknowledged (14 cases) |
| Local avatar replacement/clear with an existing saved revision before clock correction | All 14 signed offsets | New revision advances (14 cases) |
| Ordinary file transfer with receiver application clock offset (400,000 bytes) | All 14 signed offsets | Started; bytes match (14 cases) |
| Interrupted file transfer recovered after correction to the reference time | All 14 signed offsets | Recovered once; bytes match (14 cases) |

86 characterization tests pass. They are observations of the current
behavior, not desired acceptance criteria: the call expectations must change
to ringing under skew after the protocol change. The file tests inject the
receiver service wall clock explicitly and use an independent monotonic retry
clock; other host wall-clock readings and the real native transport are not
simulated by this fixture.

The previous shorter baseline had 42 tests in the wider regression selection
and 85 additional adjacent tests. A successful test of an intentional expiry
rule is not evidence that the application works with arbitrary clock drift.

## Time-dependent areas and evidence

| Area | Current evidence | Next availability check |
|---|---|---|
| Direct call admission | Reproduced above; call_service.dart compares sender time and recipient wall clock. | Complete end-to-end call, both directions and both media modes. |
| Native routed delivery lifetime | Field report Android recorded 16 forward expirations; delivery.rs has an absolute-time lifetime check. | Controlled live transport test, including real relays. Preserve bounded lifetime and duplicate suppression. |
| In-call routing, retry, silence detection | Source inspection: call_service.dart uses local wall-clock comparisons for several deadlines. | Correction in either direction while active; verify media continues and recovery timers behave normally. |
| Group call | Source inspection: group_call_service.dart uses local wall time for invite age. | Group invite and active route tests under skew/correction. |
| Avatar ordering and request/reply throttle | Local correction test passed. messaging_profile.dart orders remote updates by timestamp and uses wall-clock cooldowns. Multi-device conflict not confirmed. | Check normal updates across devices after each clock correction, including clear and older cached profile. |
| Chat send, retry, mailbox pickup | Text matrix and existing clock rollback retry tests passed on app stand. | Native and offline delivery across unequal clocks. |
| File transfer | Expanded file transfer and recovery matrix passed on in-memory transport. | Actual transfer checksum, rate and resume while clocks differ or change. |
| Message edit/order, device history, group/space sync | Selected existing tests passed; some paths already use revisions or bound timestamp ordering. | Full multi-device convergence and restart using actual transports. |
| Cloud and folder sync | Selected regression and adjacent folder tests passed; no end-to-end skew result. | Concurrent ordinary edits, rename, delete, and conflict handling after corrections. |
| Call history | Adjacent convergence tests passed at existing fixtures. | History agreement after clock correction and reconnect. |
| Identity delegation / encryption certificates | Certificate validity is deliberately tied to signed time windows. Prior field report had validity refusals. Delegation UI regression passed. | Certificate renewal with trustworthy clock evidence; diagnostic separation of expiry and not-yet-valid. Do not bypass authentication. |
| Signed discovery/routing records, relay keys, pairing, capabilities | Time-based validity is intentional; adjacent relay cache/bootstrap tests passed. | Verify legitimate reconnect/renewal under skew, preserving expiry and authorization. |
| Disappearing messages and retention | Existing selected test coverage; time policy has security/user semantics. | Confirm that real elapsed retention and cross-device deletion remain correct. |
| Nostr unavailable | Not established by this in-process stand. | Existing peer connectivity with Nostr disabled and normal alternative discovery. |
| UI time display, reporting, update schedules | By design use wall clock; not evidence of transport blockage. | Confirm that corrections do not prevent recovery or subsequent scheduling. |

## Boundaries

This pass located clock-use families, not every individual call site proof.
An initial lexical inventory yields 139 non-test Dart files and 128 candidate
Rust files using wall-clock/time conversions (including noncritical metadata
and diagnostics). Further call-site classification is needed before claiming
complete coverage. No native build or real stand was run: the external build
volume was mounted but had only about 2.2 GiB available. Field diagnostics
support the native delivery finding, but do not replace an independent
native regression. No production changes or RC in this cycle.

## First implementation cycle: local elapsed intervals

The following process-local schedules now use elapsed-time sources rather than
the mutable wall clock:

- Avatar request and reply cooldowns. Avatar creation uses the injectable wall
  clock and still advances beyond the saved revision; no wire format changes.
- Audio feedback cadence, compact call-control readiness and regular health
  backstop timing.
- Late direct-route retry cooldown and direct-route activation age.

Independent wall/elapsed clocks in the tests exercise every signed offset in
the shared matrix. The caller/receiver wire timestamps and certificate checks
are unchanged. The new tests verify ordinary request/reply cooldowns, mute
updates on a live call and repeated P2P recovery cooldowns after a wall-clock
correction. Mixed media/history clock domains and incoming-call freshness
remain separate work items; the existing skewed incoming-call baseline still
records the failure.

## Named discovery networks — design and first implementation

A discovery namespace has a canonical name (for example `production`,
`testnet`, `lab-2026`). Distinct names have distinct permanent DHT and
Nostr points. Names are lowercase ASCII, 1–64 bytes, start with a letter,
and contain letters, digits or hyphens (no trailing hyphen). Reject invalid
names rather than silently mapping them to production. No clock input is
used in the new named-point derivations.

The first Veil implementation provided the shared type and permanent point
derivation tests. The next implementation cycle selects them in the native
DHT and Nostr runtime. The deployment migration must still cover both clients
and announcing seeds.

Requirements for runtime/config integration:

- A network name is a public discovery namespace, not a password or credential.
  Maintain the existing transport/identity authentication, network-specific
  credentials, and independently scoped persisted peer lists. Custom names
  need explicitly configured network membership, not reuse of a default
  network's seed credentials or addresses.
- Use the permanent point as the ordinary public discovery entry, retaining
  the user's choice whether to query or announce. Existing public points
  remain usable during a bounded compatibility rollout; do not silently
  mix differently named networks.
- Keep direct/manual and remembered-address discovery available. The permanent
  lookup key does not require an external clock. Nostr relay event timestamps
  and TLS still have their own constraints; a label change alone doesn't
  remove them.
- Keep the original proof/authentication policies. Time-based certificate
  validity cannot be decided safely from an arbitrary peer's clock; use
  trustworthy time evidence for the remaining calendar-time checks.
- Verify named discovery and reconnect on the time-skew matrix with production
  and testnet isolated, plus a separately configured named test network.
  Check fresh installs, existing clients, disabled discovery methods, and
  a running process whose wall clock changes. No production rollout in this
  implementation cycle.

### Native runtime configuration and optional meeting-point key

The native config admits a separate public-discovery namespace:

```toml
[rendezvous]
name = "lab-2026"
key = ""
legacy = false
```

If omitted the name is the build's existing production or testnet name,
the key is empty and legacy compatibility is enabled for migration.
A nonempty key chooses a separate permanent point within the name. No lookup
or publication of the old or empty-key public point is performed for that
scope. Custom names also do not fall back to the legacy default.
The key is exact UTF-8 (up to 256 bytes), stored in local config, and omitted
from Debug output. It is not a membership credential or encryption password;
manual peers, remembered peers and other explicitly enabled discovery
mechanisms still follow their existing policies. Separate actual networks
must retain independent transport and identity authentication. No private
network's configured-only discovery policy changes.

The native runtime now uses the permanent point even in compatibility mode.
The legacy flag exists only for the original empty-key production/testnet
rollout. DHT lookup with legacy disabled does not require a calendar reading.
Nostr's TLS and event timestamps, certificate checks and an intentionally
configured announcement schedule remain time-dependent.

Validated point selection and configuration persistence, including reset to
empty key, at the requested ±2 minutes, ±1 hour, ±1 day, ±1 year and ±10 years.
Native discovery regression tests passed and the CLI compiled. No live seed
deployment, no real public-index probes, and no xVeil settings UI in this
cycle.

### xVeil settings integration

The overlay-network screen now edits the name and key as a single
identity-local stored record (`network.rendezvous.v1`). Blank name uses the
build's network; blank key is the common point. The key is obscured in the
editor and not shown in the settings summary. The exact pair is read on each
identity boot and encoded as a TOML section without logging it. An unreadable
or malformed record restricts the existing public discovery selection instead
of silently using the common point. No other identity's choice is saved when
the editing session changes underneath the dialog.

101 Flutter tests passed, including platform variants for Android, Windows and
macOS, storage/boot wiring and existing discovery regressions. One live
macOS native deferred-boot test passed against a freshly built Veil library
from 7bfa3654, with a quoted Unicode key and public discovery disabled.
The test's embedded node stopped and its temporary sockets were removed.
Windows 10/11 SSH and Poco ADB were reachable; no new builds were installed
on them in this cycle.

### Direct call freshness under clock skew

The historical direct-call failure in the baseline above is corrected at
the application signaling layer. A fresh offer from a capable caller whose
timestamp is outside the receiver's freshness window now requires a live,
authenticated confirmation of that exact still-dialing call. The confirmation
has a bounded local elapsed-time deadline and is not stored in the durable
outbox. If no confirmation is received, the phone does not ring. Existing
offer handling for older peers, contact authorization and native certificate
validity checks remain unchanged.

The same 30 audio/video clock-stand cases now reach active on both simulated
call services (2 aligned and 28 skewed cases), with a separate ordinary
cancellation test during confirmation. Messaging transport tests verify that
the new controls use the authenticated live lane without durable work.
These tests use fake media and transport, not physical calls. The sibling
relay freshness check, native packet lifetimes, certificate validity and
real-device interoperability are still separate work items. No production
deployment or release in this cycle.

### Group-room local deadlines and media liveness

GroupCallService and its production media controller now share an elapsed
clock (Stopwatch-backed). Participant liveness, audio/video repair pacing,
room banner expiry, pending room handoff, and local retention of departure
and ended-room records use that clock. Display and diagnostic timestamps are
still wall-clock readings; signed signal timestamps still use their original
ordering and authorization rules. A join from the passive banner now retains
the sender's media revision instead of using the recipient's receipt time.

Fourteen clock-correction tests (the complete signed matrix) verify that an
already admitted room remains joinable, a later remote mute is applied, and
participants/room banners expire at their original elapsed-time deadlines.
The media test additionally verifies native RTP age and diagnostic wall time
separately across a ten-year forward/backward correction. The six related
group-call and media test files pass (422 tests); analyzer is clean.

This does NOT yet make a new group invitation independent of peer clock
offset: the GroupService signed-frame admission still imposes its timestamp
window, before the room service sees the frame. That gate and group
membership/voice-channel authorization were not changed. The tests above
are local FSM/media fixtures, not cross-device signaling, and no seeds,
device clocks or releases were changed.

### Avatar revisions after an admitted device update

Avatar cooldowns already used the elapsed retry clock. The next iteration
removes wall-clock jumps from successor avatar revisions: the first v1
record retains its existing wall-time seed for compatibility, subsequent
local edits advance the saved revision by one. Local and mirrored mutations
serialize through one owner-scoped queue. If the device journal selects a
legacy mirror with a lower wire revision, the previous local high-water
revision is saved before replacement so the next local edit still advances
past it after restart. The journal-selected payload itself is not rewritten.

The 14 three-service clock cases deliver a normal owner avatar, transfer
that already admitted state to a sibling, then clear and replace it from the
sibling while the wall clocks differ and are corrected. The accepted contact
cache receives each change with consecutive revisions. Separate tests cover
concurrent local edits and a restart following a lower legacy mirror.
Four avatar regression files pass (77 tests); the device-sync domain tests
also pass (14 tests), and static analysis is clean.

This is not yet a full test of delivery through the linked-device journal.
Its signed event ordering and future-event deferral still depend on
calendar time; they were deliberately not changed. Initial legacy revision
seeding, independent/concurrent unsynchronized sibling edits, and real
device/network convergence remain to be addressed. No release or seed update.

### Deferred device-journal state and history backpressure

The bridge previously replayed its effective journal fold only at startup.
A valid state record deferred by the calendar-time admission window could
therefore remain unapplied even after the device clock was corrected.
The validated fold now optionally reports deferred scheduling metadata
(kind and timestamp only). A single local elapsed-time timer, armed only
while work is deferred, re-reads the current validated fold when a timestamp
becomes eligible. Polling checks the wall clock every 30 seconds without
reading the journal until eligibility; it coalesces overlap, retries a
temporary read failure, and stops with the owning identity. The replay
covers the gate-owned state projections (contacts, settings, call history,
read marks, group preferences/notifications, pins, sticker packs). Commands,
identity documents and the independent message/cloud bridges are excluded.

The apply gate also rechecks the existing calendar admission predicate
before a queued write starts. A clock correction while waiting does not
commit an ineligible write or leave a false applied watermark. No admission
window, signature, membership, or LWW ordering rule is relaxed. History
backpressure's two-minute wait now uses elapsed time, including a deadline
check after retrieving current recipients.

45 focused scheduler/gate/lifecycle regression tests and 9 group-service
tests passed. The scheduler test matrix exercises the actual fourteen signed
clock corrections; the journal fixture confirms a normal deferred setting
is applied after a corrected clock without restarting. Static analysis is
clean. This is recovery from clock errors, not elimination of the remaining
calendar-based event eligibility and conflict ordering. No physical device
or production network test, release, or seed update in this cycle.

### Direct-call active-session and media clock boundary

The direct-call FSM and production media controller now share one
Stopwatch-backed elapsed clock. Call-start/connection receive floors,
peer liveness, native snapshot checks, audio/video repair, P2P/relay
handover and retry deadlines, and local finished-call retention use it.
The displayed call-history timestamps and signed/serialized wire timestamps
remain wall-clock values; existing offer admission is unchanged. Media
receive counters, native audio age, quality sampling, feedback lifetimes
and repair pacing consistently use the same elapsed domain.

The local native engine and SDK source-pressure ABI still expect Unix-time
samples. Direct and group controllers now project their elapsed sample and
hold start into the current wall clock at this boundary, preserving their
actual ages and original hold duration. The native freshness checks are
unchanged. A clock correction while an old IPC sample is in flight may
still make it fail closed; a later normal sample recovers. No dependency
changes were required.

Fourteen active-call correction cases verify that flowing media does not
cause a false timeout/repair and that real silence still reaches the
ordinary timeout, including a reverse correction. Tests also verify native
snapshot timing, media timestamp projection at all signed offsets, and
unchanged group growth-hold duration across a ten-year correction.
Six related test files pass (1070 tests); analyzer is clean. This remains
an application/media simulation rather than a physical call or native
transport interoperability test. Remote signed state ordering, certificate
validity and native delivery lifetime remain separate work. No release,
seed deployment or host clock change.

### Direct-call ordered state controls

The active sender now assigns a strictly increasing elapsed order to
health, renegotiation and transport-state controls, including consecutive
same-tick operations. The legacy wall timestamp is still serialized
separately for freshness/expiry. The new order is additive on the wire,
bound to the existing call and its sender; there is no change to transport
authentication, offer admission, route qualification or terminal control.
Receivers use the order of the updated sender, and retain timestamp ordering
for legacy senders. After observing ordered state, an unsequenced state
copy from that same call/endpoint cannot replace it. Compact and durable
copies of a single route announcement retain the same order.

Durable route/renegotiation identifiers and route supersession follow
logical order, while the expiry predicate still uses the original wall
timestamp. The 14 two-service clock cases exercise normal mute/unmute and
screen start/stop through the wire, including both directions of clock
correction and delayed previous snapshots. Regression tests also cover
same-tick durable IDs and route queue supersession after a correction.
755 relevant tests pass and analyzer is clean. Both updated peers use the
new state ordering; older receiving builds keep the old ordering behavior.
The native delivery TTL, group admission and durable outgoing expiry after
a local clock change are not established by this test. No release or seed
changes.

### Local transient outbox lifetime

The repeating-delivery queues for direct call controls, group call controls
and signed group content requests now retain a process-local elapsed
deadline. At first local enqueue (direct calls: before asynchronous consent
lookup), the existing wall timestamp and original TTL are projected into
the retry clock. Retries, route compaction and worker transport admission
reuse that deadline. An idempotent enqueue cannot lengthen it. A failed
retirement retains the deadline until an authoritative outbox snapshot
establishes the row is absent; an enqueue or snapshot invalidated while
reading cannot evict a live anchor. Restored rows retain the original
wall-based age estimate at first observation, with a maximum remaining
lifetime of the original TTL, including a future-stamped row.

Fourteen correction cases cover ordinary direct/group call frames (2 min)
and group content requests (10 min) through the real app queue. Both
forward and reverse wall-clock changes leave the deadlines unchanged.
Separate tests verify a restored future stamp, correction during a
consent read, and uncertain retirement. 247 regression tests and two
additional race tests passed; analyzer is clean. Ordinary first-live
delivery admission and peer-side signed freshness checks are unchanged.
This does not establish native routed-packet lifetime under skew, nor
elapsed age across process restart without independent time evidence.
No release or seed changes.

### Local group/public content transfer leases

The process-local membership serving grant, group pull source and public
media pull source now use the same elapsed retry clock for issuance,
pruning, admission, verified-source receipts and diagnostics. Changing
system time cannot prematurely expire these leases or preserve them beyond
their original elapsed duration. The existing exact peer/content scope,
ten-minute group lease, two-minute public lease and separate membership
receipt scope are preserved. The separate signed-request verification,
calendar freshness and replay policies in the group/public-feed layers
are unchanged.

The fourteen positive/negative offset cases run for both grant types
(28 tests): an actual holder announcement delayed until the last millisecond
of the authorized lease is still received after a wall correction, and the
lease expires at its original deadline despite a reverse correction. The
group/public stream regression suite (31 tests including the matrix) and
signed admission suites (14 tests) pass; static analysis is clean.
This is an in-process message/stream stand; it does not establish physical
transfer or signed request acceptance across unsynchronized devices.
No release, seed or system clock changes.

### File serve/fetch activity and cache eviction

All writes and reads of the RAM-only serving registry's activity stamp now
use the elapsed retry clock: direct offers, recovery of stored manifests,
group registration, re-seeding and stream/datagram serving. The ten-minute
idle eviction test and oldest-entry count-cap ordering use the same clock.
The active datagram recipient's renewal and fifty-second abandonment check
also share that clock. The receiver's five-minute stale reassembler eviction
uses elapsed activity at creation and on subsequent progress. File metadata,
persistent message timestamps and authorization checks are unchanged.

The 14 signed clock corrections verify both the serve/fetch cache expiry
boundaries and, separately, a live multi-chunk datagram serve whose receiver
renews interest before the original timeout. Its complete piece is sent
despite a reverse wall correction, while a genuinely abandoned request
stops after the first batch and the original elapsed timeout. The 28 matrix
cases are included in the 54 full cache/content-service tests and 63
selected stream/datagram/group/public regression tests (117 distinct tests
passed); static analysis is clean. This covers the app's in-memory
transport and caches, not authentic native relay forwarding with skewed
clocks. No release or seed changes.

### Cloud integrity and preview retry schedules

The daily cloud integrity scrub no longer schedules a multi-year delay
when the stored last-verification checkpoint is ahead of the corrected
clock. On restart an uncertain/future or overdue checkpoint schedules
a check in one minute; an ordinary recent checkpoint retains the
remaining daily delay. After a successful pass the next timer uses
exactly 24 elapsed hours; after failure it retries in one minute.
The durable verification timestamp is still the actual wall timestamp for
display/restart estimation. Preview fetch failures retain the existing
30-second cooldown, now based on process-local elapsed time.

Two sets of fourteen offset tests exercise a stored checkpoint, the
opposite wall correction while persisting a successful scrub, and
preview fetch recovery just before and at the retry deadline. The full
cloud-service, folder-sync engine and folder-sync scheduler regression
suite passes (206 tests including the matrix); analysis is clean.
This establishes local scheduling behavior, not cloud journal convergence
between devices whose signed event clocks disagree. The existing
device-sync admission and conflict policies are unchanged. No release,
seed or system clock changes.

### Peer gap fill, own-device history and presence intervals

The peer gap-fill beacon cadence, receive action throttle, time spent
waiting for a stuck gap, recovery of previously skipped ranges, and the
re-ship/own-echo request and response windows now use the same local
elapsed clock. Existing beacon wall metadata, original message dates,
consent and message expiry are unchanged. The two-round suppression
budget and its ten-minute pause still apply. A clock change cannot
silence an answering peer for years or repeatedly exhaust the pause.

Own-device history now uses elapsed time for wake suppression,
retry deadlines/spacing, the scan cooldown and the 50-ms reply pacing.
The scan still publishes the same durable cursor and uses the existing
signed-event admission gate. Presence's 30-second per-device cooldown
and erasure comparison scheduling likewise use elapsed time. The
erasure request's existing ten-minute repeat limit and 15-minute answer
window remain intact, including the exact requested-message and device
authorization checks.

Four sets of fourteen correction cases cover ordinary gap-fill re-ship
rounds without progress, a complete history inventory rescan and
newly available old message after the full cooldown, presence announce
and a real sibling erasure request/response with a delayed reply.
The full gapfill/history/presence/peer-expiry regression suite passed
305 tests, followed by 14 additional erasure cases and a fresh passing
46-test presence suite and 28-test history/gap-fill matrix. Analysis is
clean (319 distinct tests). The history test uses an ordinary archived
message whose signed-event timestamp remains eligible; it does not
prove that fresh signed journal events with arbitrary future timestamps
can converge. No release, seeds or system-clock changes.

### Real native transport/application-clock stand

The pinned Veil `7bfa3654ad15af9e672e436d61ed04b2b4790276` and
hidden-volume `580232baeac6d2c5cf6a7885f1ab8244bae87489` sources
were built from clean submodule checkouts, locked/offline, using
separate fresh target directories outside the repository. The Veil
CLI and FFI were compiled together with the no-compiled-in-seeds
feature and their SHA-256 hashes verified before use. Compilation
under /private/tmp initially failed to load Rust procedural macros;
the same sources built successfully in the host's dedicated home
Cargo-target area, without altering the external volume or security
configuration.

The app's wall-clock injection is composed through its ordinary provider
constructors; production defaults remain the system calendar and
independent elapsed clocks. An end-to-end stand with two real embedded
nodes, three isolated local relays, real storage, normal contact consent
and anonymous transport then completed the full 14-offset matrix.
Every offset passed exact-once text reception with sender delivery
acknowledgement in both directions, an audio offer A→C, a video offer
C→A, exact call-ID matching, ringing and cancellation on both ends.
Including the reference, this was 29 delivered messages and 29 call
signaling exchanges. The gated test completed in 69 seconds. All
three relay processes and its Flutter test process were verified exited
after teardown. Static analysis passed.

Reproduce with the verified artifact paths exported as in
`test/e2e/README.md`:

```sh
TMPDIR=/private/tmp/ flutter test --no-pub \
  test/e2e/application_clock_skew_e2e_test.dart
```

This is real native delivery, not an in-memory transport, but both native
nodes still use the host's actual calendar. The injected clock models
the application layer only, in two independent provider containers
within one test process. It does not establish native certificate/routing
behavior under actual OS-clock drift, physical Android/Windows operation,
or encoded audio/video reception after a call is answered. No production
seed or release was modified.

### Active media in independent application processes

The same verified Veil/hidden-volume binaries were used with a fresh
macOS media dylib built from the pinned Veil source, with only the
synthetic test hooks enabled. The media source digest, media dylib and
WebRTC archive hashes were verified. The separate worker fixture has
an opt-in private clock control scoped to its owned temporary directory;
it does not add an application HTTP endpoint or change the system/native
clock. The worker's existing synthetic capture guard rejects an engine
without test hooks, so no microphone or camera access is needed.

Two full audio+video calls ran between independent Flutter/Veil
processes. The first required direct P2P on both ends; the second
disallowed P2P and required relay on both ends. Each call stayed active
through all 14 positive/negative application wall-clock corrections.
For each of 28 route/offset combinations, the test verified the original
call ID and media-engine epoch, more than five additional received audio
RTP packets and additional decoded remote video frames on each endpoint
after correction, fresh native audio reception and a non-stalled worker.
The relay call also started with the callee's application clock ten years
ahead; both calls ended on both endpoints while clocks differed.

`application_clock_media_process_e2e_test.dart` passed in 93 seconds.
Both worker processes, their Flutter testers, the parent tester and all
three relays were verified exited. Static analysis passed. Reproduce with
the base native gates and the verified synthetic media gate from the
E2E README:

```sh
TMPDIR=/private/tmp/ XVEIL_E2E_SYNTHETIC_MEDIA=1 VEIL_MEDIA_TEST_VIDEO=1 \
  flutter test --no-pub test/e2e/application_clock_media_process_e2e_test.dart
```

The results demonstrate media packet/frame continuity and call state
while the application's wall clock differs or changes. They do not
measure subjective sound/image quality or simulate native OS-clock
correction: the C++/Rust timestamps and the local native ABI boundary
use the real host calendar. Physical Windows/Android devices and
signed native discovery/authorization under OS-clock drift still require
separate verification. No release, seed deployment or system clock changes.

### Manual native rendezvous publication and lookup

A native operator-side defect remained after the permanent rendezvous
change: the standalone `node rendezvous --announce` probe looked up the
permanent point but only announced on a calendar epoch. It also ignored
the configured named/keyed scope and defaulted to production even for a
testnet build. This could give the operator a misleading successful
announcement while a clock-skewed client had no permanent entry to find.

Veil now selects the same configured rendezvous scope, using the build's
network when no configuration is present. An explicit standalone public
name without a config remains available; a conflicting name with a
configuration or an unreadable configured scope is refused rather than
silently falling back. An explicit manual announcement includes the
permanent point and, if legacy compatibility applies, the current legacy
point. The previous legacy point remains lookup-only. Named/keyed
permanent-only probes need no wall-clock reading, and never print the
configured key. No authentication or signed-record expiry check changes.

Four focused CLI regressions include the full fourteen signed offsets,
publication planning, namespace/key separation and a config mismatch
refusal before any network I/O. The complete CLI node-command module
passed 33 tests; 17 related DHT/Nostr/config rendezvous tests also
passed (50 distinct tests). CLI and FFI build together succeeded,
and its new offline help was verified. No test made a public DHT
announcement or modified a live seed. This closes a manual tooling
path; it does not establish fresh native connections on hosts with
incorrect OS clocks or make Nostr event timestamps and TLS independent
of calendar time.

### Native suspension detection

The native runtime previously compared wall-clock progress with elapsed
progress to detect system suspension. A large forward calendar correction
could therefore trigger unnecessary network recovery; a backward
correction could mask real suspension.

Veil now compares independent elapsed OS counters, one excluding sleep
and one including it, on macOS/iOS, Linux/Android and Windows. Sampling
rejects an excessively delayed observation and preserves the previous
baseline on a transient read failure. The old heuristic remains an
explicitly identified fallback only on unsupported platforms. The
existing network recovery action and security validity checks are unchanged.

The native suspension watcher (7), utility library (80), and related DHT
republication (8) tests passed: 95 distinct tests. The suspension tests
cover the fourteen calendar offsets, actual elapsed sleep in the model,
counter reset and missing observations. Native utility checks compiled for
Windows x86_64 GNU, Android arm64, iOS arm64, Linux x86_64 GNU and Linux
x86_64 musl; the macOS utility tests also sampled the actual OS clocks.
The Linux arm64 musl target was unavailable in the pinned toolchain.

CLI and FFI were rebuilt together from Veil
`bab294d0870e26d2d388b32f7e879d0db368496f`; artifact hashes were checked
before rerunning the real embedded-node application-clock E2E test.
All fourteen offsets passed again in 64 seconds. All three relay
processes and the Flutter tester exited after teardown. This validates
the application-clock delivery regression with the new native binary,
not actual physical suspend/resume or OS-clock drift on other devices.
No production seeds or releases were modified.

### Real application-clock file transfers

Two independent application worker processes and three isolated native
relays transferred files using the ordinary send and requested download
paths. The receiving worker initially did not have the file, and a
different deterministic 256 KiB binary payload was generated for each
exchange. The test compared every received byte against the source.
After the reference transfer, worker C applied each of the fourteen
positive and negative offsets while worker A retained the reference
clock. A file was sent and downloaded in each direction at each offset.

All 29 transfers (7,602,176 bytes in total) succeeded, including both
directions at ten years of application-calendar disagreement. The test
completed in 54 seconds and static analysis passed. Both workers,
their Flutter testers, the parent tester and all three relays were
verified exited. The native Veil and hidden-volume artifact hashes and
source revisions were checked before the run.

```sh
TMPDIR=/private/tmp/ flutter test --no-pub \
  test/e2e/application_clock_file_process_e2e_test.dart
```

This proves real file-content availability and integrity at each
application-clock offset. It is not a throughput benchmark, does not
correct the clock in the middle of an individual download, and does not
change the actual native or OS clock. No public seed or release changed.

### Clock correction during a large file download

An additional native process stand exercised two distinct 64 MiB files
with deterministic binary contents. On the first transfer A→C, C's
application clock advanced ten years after the destination had reached
262,144 bytes. On the reverse transfer C→A, C was the sender and its
clock changed from ten years ahead to ten years behind after the
destination again reached 262,144 bytes. The private fixture acknowledged
each correction before the transfer completed; the respective observed
destination extents then were 4,718,592 and 4,456,448 bytes, well short of
the expected 67,108,864 bytes. Both downloads completed and their SHA-256
digests and lengths matched their sources. No transfer was restarted.

`application_clock_file_correction_process_e2e_test.dart` passed in
38 seconds, as did static analysis. Verified native binary hashes and
source revisions before the run. Both worker processes, their testers,
the parent tester and the three local relays exited. This proves live
sender/receiver application-clock correction, including a 20-year jump
between two offsets, during actual file transfer. It does not change the
OS calendar or validate native signed-token expiration under OS drift.

### Group-call signaling recovery after calendar correction

GroupService previously shared its durable mutation timestamp high-water
mark with ephemeral call signal timestamps and the receiver's freshness
reading. A temporary forward calendar correction could therefore leave
new calls using the previous future calendar value even after the clock
was corrected. Group call emission now has its own bounded ordering
stamp, and freshness checks read the actual current calendar rather
than advancing the durable counter. The short-lived received-signal cache
uses process elapsed time, independent of calendar corrections.
The existing timestamp validity window, signature checks, current
membership, epoch, and channel authorization remain unchanged.

The normal group and group-call provider constructors now accept the
same application-clock dependency used by the earlier two-node fixture.
The production default remains the system calendar. The diagnostic
journal keeps a bounded `groupCallCalendarMismatch` direction code
when a verified member's signal fails the existing freshness rule; it
does not record the absolute timestamp, room ID, or identity.

The regression uses ordinary calls and group changes, first at every
positive offset in the seven-magnitude matrix and then after restoring
the calendar to the reference. New announce/join exchanges deliver in
both directions after correction without a restart. A separate
independent one-hour disagreement still fails the existing freshness
rule and the next ordinary call succeeds after correction. The
diagnostic retention test confirms the mismatch code survives unrelated
busy transport events. The group/call/media regression passed 888 tests
(48 existing skips); the final group-call and diagnostic selection passed
69 tests. Static analysis passed.

This removes a persistent failure after time correction; it does not
establish group calling with independently incorrect clocks while the
signed validity policy applies, or actual group media over separate
devices. The earlier native transport/media tests cover direct calls.
No release or production seed changes.

### Identity document refresh and real linked preference recovery

The group's local cached identity-document retry and refresh cadence
previously depended on wall-clock subtraction. A backward calendar
correction could postpone a needed read; a forward correction could
trigger it prematurely. Both the unresolved-document (three seconds)
and held-document (one minute) paths now use a per-provider elapsed
Stopwatch. Explicit post-link/revoke refreshes and certificate
authorization are unchanged.

The normal device-state bridge's emission timestamp, validity gate and
deferred replay scheduler now observe the same injected application
calendar as the GroupService validated fold. Message status/edit/delete
mirror timestamp producers also use that same application clock; the
default is unchanged (system calendar). No signed-state validity
predicate or LWW ordering rule changes.

The native linked-device preference process stand starts two independent
workers, links their identities normally, and changes the real
reaction-visibility preference. It verifies successful application with
the recipient two minutes behind. With the recipient ten years behind,
the new ordinary preference is visible in its validated durable group
journal but not yet applied, as required by the existing calendar
eligibility policy. Returning its application clock to the reference
causes the existing deferred replay timer to apply the exact journal
winner within 30 seconds, without restarting, sending another change,
or requesting a resync. The test passed in 58 seconds, and both
workers and the three isolated relays exited. The 47-test focused
document/bridge regression and static analysis also passed.

The result verifies deferred recovery with actual storage and native
transport, not independent OS clock skew or removal of the signed
state-calendar eligibility rule.

### Linked-device chat history and edits on native transport

Three independent application processes used the real embedded nodes
and three isolated local relays. A and B were linked to one identity
through ordinary adoption; C was an accepted contact. B underwent all
fourteen signed application-clock offsets, while A and C remained on
the reference clock. At each offset an ordinary A→C message and C→A
message appeared exactly once on all three devices, retaining their
original IDs; an edit initiated on A also converged to the same body and
ID on all three. After correcting B's clock and restarting its process,
all 29 distinct messages (including the reference) and all 15 edits
remained correctly stored with no duplicate IDs.

The native process test passed in 67 seconds. All worker and relay
processes exited and the artifact provenance was verified. This
establishes the linked receiver's live and cold history convergence
under the application-clock matrix. It does not exercise B originating
messages while skewed, or the separate native/OS calendar.

### Shared-folder egress accounting

The local shared-folder rate window now advances using a process elapsed
Stopwatch rather than calendar subtraction. Capability expiration,
authorization, byte limits and concurrency limits are unchanged. The
existing quota regression uses a stationary calendar and an independent
elapsed counter to verify normal window turnover. The complete
folder-share and capability regression selection passed 118 tests,
including existing expiration tests. Static analysis passed for both
this change and the linked history stand. No release or production seed
changes.

### Cloud index reconciliation after calendar correction

The personal cloud's validated record projection previously discarded
clock-deferred entries from the materialized view, and reconciliation was
only triggered by group changes. Correcting the clock without another
group change could leave a received file, folder update or replica claim
unapplied indefinitely. The validated record inventory now optionally
reports the already deferred kind and timestamp; the cloud tracks only
its three owned record kinds, uses the existing elapsed polling scheduler,
and re-reads the authorized journal before reconciling when eligible.
Concurrent inventory work causes a later retry, not a second concurrent
scan. The scheduler closes with the owning identity, and no idle full
journal scan is scheduled. Signed-event eligibility and the normal cloud
fold/authorization checks are unchanged. The provider uses the shared
application calendar for its metadata and an independent elapsed retry
clock.

A focused synthetic, quiet-journal test confirms that a normal deferred
file row triggers no additional scans while the receiver's clock remains
incorrect, appears after correction without any change event, and does
not cause repeated idle inventory reads. The generalized scheduler's
kind filter is tested separately.

The native two-device cloud stand also passed (47 seconds): with the
receiver two minutes behind, a new 32 KiB file appeared, was requested
and verified against the immutable content manifest. At ten years
behind, a second normal file's row was already present in the validated
durable group journal but was not yet materialized by the cloud. After
correcting its reading clock, it appeared and was fetched and verified,
without a forced resync, restart or re-publication. At ten years ahead,
ordinary folder creation, rename, file move and file deletion initiated
on the reference device converged on the receiver. All three relays and
both workers exited. The native binary hashes and pins were verified.

225 cloud/scheduler/lifecycle/folder-adapter tests passed, including
the qualification against the complete verified native SDK; static
analysis passed. Actual native/system-clock validity, originating
cloud updates on a far-skewed device, and shared-document/capability
registry behavior are separate concerns. No release or public seed
changes.

### Native recovery pacing for unanswered sends

Native Veil's process-local unanswered-send recovery tracker took
Unix seconds from the sender. A calendar correction could therefore
distort the local minimum age, recovery window and rest period.
The tracker now owns a monotonic elapsed-clock origin and accepts no
calendar value at its production call sites. Its limits and recovery
actions are unchanged. Document/certificate validity is evaluated
separately in the protocol calendar domain, not with the elapsed clock.

Six focused elapsed-time tracker cases (including an elapsed origin of
zero) passed, as did all 18 related local runtime-state tests, seven
send/ad tests and seven suspension tests (32 distinct tests).
The CLI and full embedded FFI were rebuilt together from the clean Veil
revision `f6877c8eee3d2ac96c356f1c2c0a83e3f2d436a7` with the established
embedded and packet-tunnel features. The exported embedded-node symbol
and artifact hashes were verified before starting the stand. All
fourteen application-clock offsets passed again in the real native
message/ringing test (78 seconds). The tester and all three relays
exited. This proves ordinary delivery regression and local elapsed
recovery pacing; it does not constitute an OS-calendar test of signed
native protocol validity. No release or production seed changes.

### Local credential calendar diagnosis

The native FFI now exposes diagnostic-only effective calendar bounds for
the locally held, signature-verified identity document, matching the
live identity and physical device key. The bounds account for the
document, its active signer and the local delegation and use the
existing native lower-bound tolerance. They are not an authorization
decision: ordinary live verifier and all certificate/replay checks
remain unchanged. A missing, unreadable or invalid document remains
unavailable.

The app now distinguishes a signed credential that has not yet entered
its validity window from an unavailable or expired credential. Its
network banner, network settings, security center and devices screen
show the corresponding clock-correction notice, suppress an unrelated
seed offer and do not offer renewal for the not-yet-valid case. The
renewal action rechecks this condition at execution time, and the
offline export path remains available. The expiry notice also explains
that the verdict is based on the local clock and that the date should
be checked before renewal. A device whose clock was already far ahead
at boot is not distinguishable from a truly expired certificate solely
by this local evidence.

The header and ABI contract were regenerated together (Veil
`c034aaa46060ef496be14b8db5764fa75496ad9d`). Twelve native identity/
signature tests and two contract tests passed. The 57 Flutter
diagnostic/UI/renewal tests passed, with a final seven-test renewal
rerun. A fresh full embedded library was built, its exported symbol
and artifact hashes verified. The native disposable real-stack
credential test checks all fourteen simulated diagnostic clock readings
against the actual signed bounds, as well as unreadable local material.
The real trusted renewal test also passed (both live tests, 22 seconds).
The test process exited. Static analysis is clean. No system clock,
production seed or release changed. This is diagnosis of the local
credential interval, not verification of arbitrary remote clock drift.

### Renewal after an observed calendar discontinuity

A process-local calendar/elapsed comparison now guards both the deliberate
credential renewal action and the opportunistic renewal that accompanies
other recovery-secret operations. A discrepancy greater than one minute
stops silent renewal; the original observation is retained until continuity
returns or the user explicitly confirms the displayed date and time.
Confirmation is rejected if the clock changes again while the dialog is open.
The renewal's existing staged-write authorization callback also checks
continuity before native signing and before committing the amended material.
Closing, locking or changing identity retires the confirmation dialog. The
ordinary trusted-device renewal and credential verification are unchanged
when continuity holds, and the quiet renewal does not prevent local export
or another operation the user explicitly requested.

The guard does not establish absolute time, trust Nostr time, alter the
system clock, or authorize an expired credential. If the clock is already
wrong when the process first observes it, this comparison cannot detect
that initial offset. A suspend on an OS where the monotonic clock excludes
sleep can conservatively require confirmation as well. Eliminating the
remaining dependence on externally meaningful signed validity windows is
a separate protocol/security design question, not a timer substitution.

All fourteen offset directions from two minutes to ten years, correction
without confirmation, stale confirmation, cancellation and explicit UI
confirmation are covered. The focused group-service test verifies that
opportunistic renewal does not even read the credential after a jump and
resumes the normal path after correction. The 44-test renewal/notice/trust
regression suite passed using the provenance-checked native library at
`c034aaa46060ef496be14b8db5764fa75496ad9d`. The 24-test interactive
renewal suite was rerun after adding dialog lifecycle handling. No release
or production seeds changed.

### Remaining local pacing — mailbox, ratchet, video and operation waits

The follow-up design retains each device's original calendar dates for
user-visible creation, receipt and history metadata. It does not synchronize
a device's clocks from arbitrary peers or use peer calendar claims for
authorization. Only the following process-local durations were changed:

- Ratchet write coalescing uses an independent elapsed clock, preserving the
  immediate durable path and the existing write-before-acknowledgement order.
- The mailbox burst window, drain notification debounce and publisher retry
  cadence use elapsed time. The initial refresh lead is projected onto the
  elapsed clock; a subsequently nearer signed key expiry can trigger earlier
  re-resolution after the existing minimum retry gap. The native signed key
  expiration and confirmation checks are not modified.
- Frame decode pacing, Android texture frame age, network-connection age
  displayed in the banner, managed node job polling and Windows VPN helper
  wait budgets use process-local elapsed time.

The mailbox burst window passed the fourteen offset directions, with both
ten-year jumps additionally checked against the local publisher retry gap.
A controlled progression test checks ratchet flush batching and durable
completion. The broader ten-file Flutter regression suite passed 188 tests
before adding the final two focused tests; all 16 focused tests passed after
their addition. No system calendar, production seeds, release artifacts,
signed authorization policy or user-visible event dates were changed.

### Local endpoint recovery and attachment preview pacing

The P2P endpoint announcement, automatic-share coalescing, warm throttle,
route-check cadence, denied-warm retry and own-device catch-up throttle now
use elapsed time. The automatic-share cache survives provider reconstruction
within a node boot, so its default elapsed source is shared by instances.
The existing wire timestamp/revision and policy/admission checks remain
unchanged. Local attachment and sticker preview reads in direct and group
chats use elapsed time for their short retry interval.

The endpoint regression explicitly corrects the wall clock by ten years in
both directions while holding elapsed progression independent. It verifies
that ordinary endpoint announcements stay paced and that existing wire
revision semantics are preserved. All 99 endpoint tests and 25 adjacent
attachment/chat/sticker tests passed. Static analysis was clean. No release,
system clock, or production seed updates.

### Durable download intent after calendar correction

A startup read previously filtered any request whose stored date appeared
more than 14 days old. A forward calendar jump could therefore make an
unfinished user-selected download disappear and a later registry write
could permanently remove that request. Now the existing age threshold
parks automatic retries rather than discarding the durable intent. A
re-offer or holder wake cannot override the local pause. Only while a
calendar-deferred intent exists, an elapsed one-minute timer rechecks local
calendar eligibility; reconnect also rechecks immediately. Correction
releases the existing request without discarding the destination or pieces.
An explicit retry records a separate local retry date, retaining the
original request date. Both old registry layouts remain readable, and
cancellation and completion still retire the exact durable record.

The calendar date is a local retry-budget hint, not authorization to
access remote content. This change neither changes signed expiry nor
trusts another machine's clock. Without a trustworthy elapsed measurement
across power-off, the existing age threshold remains a conservative
background pause; an explicit request is never silently discarded for age.

The 30-test clock selection passed, including all fourteen offset directions
for file transfer and recovery, a preserved durable intent across a ten-year
forward jump followed by successful checksum-verified recovery, and an
explicit retry whose original date survives restart. The 34-test registry,
restart and cancellation selection passed; seven final focused tests passed
after fencing calendar-deferred automatic preparations and re-offers.
Analysis is clean. No actual system clock or release changed.

### User-visible dates independent of direct-message ordering

Direct-message records now retain two optional, local informational
metadata fields: the receiving device's calendar reading when it accepts
the inbound row for storage, and the sender's original calendar claim
when available. Existing bounded timeline/order timestamps, sequence
handling, signed authorization, expiry and gap-fill are unchanged.
Duplicates and normal storage copies preserve the previously recorded
dates; legacy rows remain readable with absent metadata. New rows projected
from linked-device history record their local arrival without presenting
the mirrored timeline value as an original unverified sender claim.
The optional dates are not added to the peer event protocol.

The local message-information sheet displays both dates, explicitly
labelling the sender's time unverified. It scrolls within its safe-area
bounds. Direct text, contact introductions, content offers and legacy file
receipt paths record the available metadata. Original date preservation
was verified across duplicate arrival, storage close/reopen and a far
future sender reading without changing the existing timeline bound.
The UI test confirms distinct local and sender dates.

The 84-test chat/gap-fill selection and 240-test storage/ordering/mirror/
device-history selection passed. The focused persisted-date and message-info
widget tests passed, as did static analysis. Group-message local receipt
metadata, read-watermark ordering and other dated user policies are separate
work. No native build, release or system calendar change.

### Direct-chat read state independent of calendar ordering

A local mark-read formerly advanced only a calendar watermark. Reading a
message before correcting a clock backward could therefore cause the next
ordinary messages to be classified as already read. The durable local
read state now records per-author sequence positions and the unread
counter and direct-mention notification selection use the same predicate.
Legacy rows without usable positions still have a calendar fallback.
User-visible dates, read-after retention and the legacy calendar watermark
are retained; calendar metadata alone cannot advance a logical position.

Portable positions are kept separate from locally allocated legacy
sequences. A newly received original wire sequence is marked as portable
in local message metadata; admitted own-device mirrors can carry that
metadata. Only the direct peer's portable position is published as the
additive readPosition device-journal event. The fold and apply gate rank
that one value by sequence rather than calendar order; ordinary signed
journal admission and clock eligibility remain unchanged. The same
portable state is exported and included in history backfill. Legacy
clients still understand readMark; they do not understand the additive
event. New logical state takes precedence over legacy calendar marks, so
a calendar-only client cannot advance that state based on an unseen
sequence. Old locally allocated positions are deliberately not shared.

The real messaging-service path was checked after a ten-year clock
correction, with the existing date information retained. The storage
test checks a local read, calendar rollback, a newer incoming message,
portable-vs-local separation, non-regressing remote marks and reopening
the store. A two-service test checks the new read tap and mirrored apply
without echo. The 21-test focused lifecycle/sequence selection and 288-test
device-sync/history/archive/notification selection passed. Three final
focused history/export/reopen tests and the actual incoming-message test
also passed. Static analysis is clean. Group read state and signed calendar
admission are not changed by this direct-chat work. No release or
production deployment.

### Group read state and legacy file receive lifetime

Group chat unread counts and mention selection now use the validated
author-chain position. The scope is the existing message-chain scope
(channel, encryption epoch, lifecycle generation, authenticated writer
and author), compacted into a deterministic hash for local read metadata.
A read operation records the positions of the materialized messages.
A pre-upgrade group with no logical read record retains its legacy
calendar interpretation until it is marked seen. Legacy calendar marks
remain for compatibility but cannot eclipse newer logical positions.
The new read-record file avoids a small settings-value limit for larger
groups; read writes and mirror applies share a per-group serialized lane
and are drained before identity shutdown. A purged Space retires this
file and late read marks cannot recreate it.

The additive groupReadPosition own-device event merges per scope by
sequence. Signed device-journal verification and calendar eligibility
are unchanged. No message timestamps, signatures, membership checks,
retention rules or access to group history are modified.

The real group-service fixture checks local read, a ten-year clock
correction, a new message from the other member, reopening the group
and applying a logical read mark to an independent service holding the
same verified snapshot. The legacy timestamp cannot suppress the new
message. Group read cleanup is also covered in the Space purge test.

The legacy multipart file receiver now uses elapsed activity timestamps
for stale-slot reclamation. Forward correction alone does not evict an
active receive, and an expired elapsed slot can be reclaimed despite a
backward correction. File metadata dates and admission checks remain
unchanged.

Six focused group/transfer tests, 16 group-list/unread/preview tests,
140 adjacent device-sync/notification/transfer tests, and four final
group/purge tests passed. Static analysis was clean. No system clock,
production seeds or release changed.

### Space publication unread state

Space feed paging and chronological display continue to use the existing
bounded publication-date cursor. Reading the feed now records the highest
visible publication-root sequence for each existing authenticated author
chain/lifecycle generation, stored in a local logical read-position file.
It does not use the chronological cursor to decide whether a new chain
position was already read. Legacy local cursor records remain readable
until the next explicit feed read. No new public-feed wire data or
authorization policy is introduced.

Both member and public-only subscription projections use this predicate.
Local group/feed read state shares the same per-Space serialization lane.
Unsubscribing from a public Space or purging a deleted Space removes the
new local read file. The user's old publication dates remain unchanged.

A real two-service test publishes and reads a post with a ten-year-forward
calendar, then starts the publisher with its corrected clock and publishes
a higher sequence with an earlier calendar date. The new publication
remains unread on the receiver and after reopening its store, while
chronological feed order is unchanged. The existing public-subscription,
private encrypted post, paging and Space deletion tests pass (six final
tests; clean analysis). No release or production change.

### Silent-peer redrive and legacy stream negotiation

Durable control-frame redrive now keeps the wall observation date alongside
a process-local elapsed projection. Probe spacing, the long-silent peer
threshold and waking the queue on authenticated traffic use the elapsed
projection, rather than comparing calendar dates at every retry. Persisted
calendar observations are projected once when loaded; future observations
start at zero elapsed age, not at a future retry deadline. A late storage
read cannot overwrite a newer live observation. Last-seen persistence
coalescing and the five-minute fallback cache for legacy stream negotiation
also use elapsed time. Device-unlink suggestions consume the elapsed
silence; original observation dates remain available for display.

Tests exercised a forward and backward ten-year correction during a
silent-peer retry, wake on return, last-seen writes, and sequential and
range-mode file downloads with the five-minute fallback-cache boundary.
The 61-test durable redrive/flush/silence regression and 13-test final
selection (including device settings) passed, with clean static analysis.
A process restart still estimates prior silence from the saved calendar
observation; it cannot measure elapsed power-off time without trustworthy
continuity. No signed validity, authorization or replay check changed.
No release or system clock change.

### Local group and document replication queue age

The six-hour local housekeeping limit for durable group/document
replication (both whole frames and slices) now uses an elapsed deadline.
The deadline is established at new admission, before storage I/O, or
projected once from the stored calendar stamp for an existing row. A
duplicate admission with the same stored stamp cannot refresh this
deadline. The first inventory after a concurrent write retains the
candidate anchor until it can observe the committed row; invalidated
snapshots cannot apply an old row's age to a replacement. Retained
ordinary events, destination checks, complete-transfer admission/ACKs
and all signed-state validation are unchanged. Address-announcement
freshness is unchanged. Backlog log throttling uses the elapsed clock.

The new regression covers small and chunked group snapshots, chunked
document state, idempotent re-admission, previously stored rows, a
ten-year forward correction before the first flush and a ten-year
backward correction before elapsed expiry. A future-dated restored row
is bounded by the normal elapsed age; a genuinely old restored row
retains the existing housekeeping policy. Ordinary events remain in
the durable queue. Twenty focused tests and 116 adjacent tests passed
(14 existing skipped tests); static analysis was clean. This does not
establish reliable elapsed time across shutdown with a wrong calendar.
No release, native verification or production state change.

### Open-chat read notifications and presentation-only showing duration

The direct-chat screen now detects newly rendered message IDs in its
current bounded page, not increases in the greatest calendar date. A
later arrival with an earlier or identical date still reaches the
existing sequence-based mark-read path. An unchanged page, a status
change, or a removal does not re-notify by itself. The foreground
guard and original message dates remain unchanged.

For direct and group/Space local hide-after-read windows, each active
showing record now retains its elapsed start in memory, with the
original calendar date still persisted. Restored records project their
age once; a future date starts at zero elapsed age. Bounded entry
merging uses the earlier elapsed observation and its original date
rather than the lesser calendar value. Group showing mutations have
a separate per-Space serialization lane (not the read watermark lane,
which invokes presentation reads) and drain before shutdown.

The tests check real direct/group presentation with ten-year forward
and backward corrections, expiry at the elapsed boundary, retention
of the original message and date, bounded observation compaction,
equal/earlier-date arrivals on an open chat, and the foreground
guard. All 72 focused tests passed; five device-group presentation
isolation and four own-device history policy tests passed. Static
analysis was clean. The inherited wall-based coverage watermarks
and separately signed post-time expiry/retention rules are not
redefined by this countdown change. Exact elapsed age across
power-off with an already incorrect calendar remains unidentified.
No release or system clock change.

### Hosted public-file and folder-share lifetime cap

A locally observed bearer-share lifetime now has an additional elapsed
upper bound. Newly minted file and folder links anchor that bound before
the asynchronous codec/registry handoff. Restored local rows project
their remaining calendar interval once. The original authenticated
absolute expiry is still mandatory on both the host and recipient;
the new bound is conjunctive and cannot authorize a link the existing
expiry gate would refuse. The same bound survives endpoint replacement
and listing refresh within the cloud service lifetime. Confirmed
revocation and uncertain registry commit handling remain authoritative.

The owner-facing state and missing-host retry selection use the bound,
as do actual file and folder serving admission checks. Existing
authorization, MAC/AEAD, withdrawal, endpoint identity and registry
validation rules are unchanged. The local clock still cannot be
established as correct at process start, and the elapsed upper bound
does not measure power-off or guarantee arbitrary receiver clock
independence. No on-wire or durable link format change.

Independent calendar/elapsed fixtures exercise the 24-hour grant
boundary across ordinary file and folder endpoint recovery. The existing
calendar refusal remains present; correction within an unexpired
elapsed interval restores the prior availability. The complete 133-test
cloud capability/folder regression passed, then eight focused boundary,
restore and withdrawal tests passed after the safe duration-projection
arithmetic refinement. Static analysis was clean. No system clock
change, deployment or release.

### Sleep-inclusive monotonic intervals

The shared process-relative elapsed clock now uses the continuous
system clock when its platform API and ABI are available: Darwin
`clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW)`, Linux/Android
`clock_gettime(CLOCK_BOOTTIME)`, and Windows 10/11
`QueryInterruptTimePrecise`. These are not UTC readings. The elapsed
origin still belongs to the process and is never serialized as a
calendar timestamp. Other platforms or a failed/discontinuous native
reader use a stopwatch anchored at the last observed elapsed reading,
with no wall-clock substitution and no backward movement.

The helper covers the existing messaging retry, mailbox, cloud, P2P,
ratchet and call elapsed consumers, as well as credential calendar
continuity and renewal retry, hosted share lifetime and group
presentation-only showing duration. Existing wire/calendar timestamps
and signed validity checks remain unchanged. A simulated ten-hour
suspend (native clock advances while the process stopwatch remains
paused) does not by itself demand date confirmation; a later two-minute
calendar discrepancy still does.

Sources for the system API semantics:
- https://developer.apple.com/documentation/kernel/1646199-mach_continuous_time
- https://www.man7.org/linux/man-pages/man2/clock_gettime.2.html
- https://learn.microsoft.com/en-us/windows/win32/sysinfo/interrupt-time
- https://learn.microsoft.com/en-us/windows/win32/api/realtimeapiset/nf-realtimeapiset-queryinterrupttimeprecise
- https://developer.android.com/reference/android/os/SystemClock

The real macOS native clock was exercised within Flutter. Android NDK
compile-time assertions verified timespec size, member offset and
CLOCK_BOOTTIME on armv7, arm64, x64 and ia32. Actual Android and Windows
native execution has not yet been tested. The 44 focused clock/renewal
tests, 539 adjacent service/media/presentation tests, 117 clock-matrix
tests, and 28 final focused lifetime/renewal tests passed. Static
analysis clean. No device was suspended, no OS clock or release changed.
Cold process restart still requires boot-continuity evidence before
persisted relative age can be trusted.

### Hosted expiry across process restarts within the same OS boot

New locally hosted file and folder links now retain a bounded local
elapsed deadline in their identity's storage. This witness is separate
from the link, synchronized registry and archive events, and binds the
share ID and original authenticated calendar expiry to the local boot
session and continuous uptime. The original calendar admission check
remains mandatory. Local elapsed evidence can only shorten its effective
lifetime; it does not grant access past the authenticated expiry. A
calendar-refused row with an unexpired same-boot witness remains available
for recovery after clock correction, without hosting while refused.

The optional boot evidence uses the Darwin boot-session UUID, Linux
kernel boot ID, Android kernel boot ID or an installation-local non-backed-
up random nonce paired with Android BOOT_COUNT, and a read-only optional
Windows boot-environment identifier. Unsupported or unavailable evidence
is never replaced with a guessed wall-clock boot time. Windows' native
query is an internal interface and must be treated as optional
(https://learn.microsoft.com/windows/win32/api/winternl/nf-winternl-ntquerysysteminformation).
Android's no-backup storage semantics are documented at
https://developer.android.com/reference/android/content/ContextWrapper.html.
No boot identifier is transmitted to peers. No additional peer time
trust or change to the link format is introduced.

The 137-test cloud regression passed, including a 24-hour file and folder
lifetime spanning service restarts, a ten-year calendar discrepancy and
its correction, expiry at the original elapsed boundary, mismatched boot
sessions and unavailable/regressing uptime. The native macOS boot marker
was exercised; the Android fallback Kotlin source compiled against API 36.
Android and Windows runtime boot marker support remains unverified. This
is not continuity across OS reboot/power-off, nor a solution to global
certificate validity in an untrusted calendar environment. No OS clock,
production node or release was changed.

### Credential calendar continuity across same-boot application restarts

The existing local delegation-renewal calendar guard now has an optional
profile-local witness consisting only of the hashed OS boot marker, a
calendar observation and continuous uptime. Production bootstrap restores
this witness before an identity can be opened; it is not written in response
to unlocking a specific identity and has no identity data or keys. The
bound preference owner prevents a late write from landing in another profile,
and the witness is not in the device-settings synchronization allowlist.

When the same OS boot continues, compare elapsed uptime since the prior
observation with calendar progress. A discrepancy exceeding one minute
prevents silent renewal (including opportunistic group-service renewal).
A matching correction can restore continuity, or the existing explicit
confirmation dialog can re-anchor after showing the current date. A second
calendar correction while the dialog is displayed invalidates confirmation.
The initial observation is not replaced on a same-boot discrepancy.
The UI and quiet renewal paths wait for bounded witness initialization.
Ordinary process-local observation remains when the platform or preference
storage cannot supply optional evidence. A different OS boot is not
comparable and must not be interpreted as elapsed continuity across power-off.
This changes no signed document, certificate validity rule, authenticated
peer check, recovery credential or publication protocol.

Unit fixtures cover both directions of two minutes, one hour, one day, one
year and ten years across process restart, sleep-inclusive elapsed progress,
stale confirmation, malformed and regressed observations, missing boot
evidence, and an outstanding startup read. The production preference adapter
was exercised against the profile lifetime wrapper, including retirement and
exclusion from synced settings. The final 95-test clock, renewal, preferences,
widget and startup suite and one targeted group quiet-renewal test passed;
the broader preceding group regression had no group-service failures (the
initial widget-only initialization failures were corrected by loading the
witness at production bootstrap rather than in widget construction). Static
analysis is clean. No system clock, production node or release was changed.

### Group signature cache and local model inventory window

The group verification cache retains its original five-minute calendar
upper bound and now also has a sleep-inclusive elapsed upper bound. A
calendar discontinuity relative to elapsed time forces a fresh native
verification, including for previously cached refusals; a stale cache
entry is removed before calling the verifier again. This does not change
any signature, document, delegation, author/key or expiry check. A normal
elapsed/calendar progression still reuses the exact same verdict until its
local cache lifetime is over.

The model inventory answer window now stores only local elapsed durations.
The 90-second interval starts when the specific peer is asked and cannot
be lengthened or prematurely ended by a change of calendar date. Existing
contact, request, row limits and disposal checks are unchanged. No wire
format change.

Native group cache verification used the existing SHA-256-verified Veil
`c034aaa46060ef496be14b8db5764fa75496ad9d` artifact. Ordinary valid rows
were reverified across independently injected +/-2-minute, hour, day,
year and decade calendar corrections; stable readings reused the cache.
Model response tests include the exact elapsed deadline and the first
microsecond after it. The 142-test native/cache/inventory/transport/UI
regression and 26-test final focused rerun passed; static analysis clean.
No system clock, seed, release or test-stand configuration changed. At
this check ADB listed no Android device and both known Windows stand SSH
ports timed out, so actual Windows/Android execution remains pending.

### Public directory refresh and preservation of a temporarily refused link

The public-directory publisher now reads the exact locally owned folder
capability's elapsed lifetime from the host service. A calendar refusal
with an unexpired local witness pauses publication rather than creating
an irreversible withdrawal. It preserves the same saved directory and
share reference, including across a same-boot app restart; when the
calendar gate becomes satisfied again it can publish the original link.
An ended elapsed lifetime or confirmed withdrawal cannot be extended by
the directory. A temporary failure to read host lifetime pauses rather
than deleting or sending, and repeated timed-out checks join the same
underlying owner read. Explicit user withdrawal is unaffected. Without
usable local evidence the pre-existing authenticated calendar lifetime
remains the boundary; remote pointer validation is unchanged.

Pending publication acknowledgement and old-share cleanup use the local
continuous age for re-publication pacing. The carrier is calendar-signed,
so a significant change in the calendar context independently invalidates
an old publication's suitability for reuse. No deadline, signature,
capability or wire field is relaxed, and no pointer can publish after
its known local elapsed lifetime has ended.

The 165-test public-directory, cloud capability/folder, local expiry and
widget regression passed, including a retained same-boot folder witness
under a ten-year calendar discrepancy, correction, and the original
elapsed expiry. The public-directory tests additionally assert pause
without revocation, close/reopen, recovery with the same recorded link,
explicit withdrawal, ordinary carrier refresh and timed-out owner read
coalescing. The final 29-test directory suite passed; static analysis is
clean. No host clock, production seed or release changed.

### Collaborative-document compaction and local editor freezes

The owner's quiescence round now has a purely local continuous elapsed
lifetime (the existing two-minute default). Retry, round reuse, status,
ACK admission and automatic compaction use that same bound. The round
is rechecked after asynchronous state admission and immediately before
the durable compaction commit. Calendar dates remain in the signed
records for their existing purpose; the signed document, exact root,
state, challenge, required editor and membership checks are unchanged.

An editor's existing ten-minute local write-freeze is now measured by
continuous elapsed time, with an optional encrypted local same-boot
uptime witness in the existing freeze record. Its format remains v1
with an optional field; it is not part of the replication wire frames.
An ordinary app restart restores the remaining elapsed interval rather
than letting a calendar change release it early or extend it. On a
legacy record or different boot without trustworthy continuity, the
editor conservatively holds a new bounded local freeze; if the OS can
supply a new boot witness, it persists that recovery window before
later same-boot restarts. This does not claim to know elapsed power-off
time. A valid accepted root transition still releases the freeze.

The 129-test document replication, store, editor lifetime, envelope,
payload and CRDT regression passed. The final ten targeted tests cover
ordinary successful compaction with independently corrected calendars,
expiry during asynchronous compaction preparation, same-boot editor
restart and the conservative different-boot recovery window, elapsed
round expiry with a stationary calendar, and existing signed-state
checks. Static analysis clean. No OS clock, production node or release
changed.

### Local lifetime and automatic renewal of shared-document hosts

The shared-folder member content host is a local service whose authorization
comes from the validated current document epoch and served set, not a bearer
link. Its previous 30-day process-local service lifetime was based on a local
calendar timestamp and was never renewed for an unchanged epoch. Such a host
could remain registered yet silently stop serving files.

The document service now owns a 30-day continuous elapsed lease for that
local host, and renews it only after the regular revalidation of the signed
document, current membership and servable files. A lightweight local timer
checks for approaching lease expiry; it does not read storage or send network
traffic when the lease is healthy. Renewal retains the existing endpoint
and epoch. An ended or retired lease does not answer while renewal is not
established. Existing revocation fences and immediate epoch teardown are
unchanged. Explicit calendar deadlines on non-local host instances still
require their original calendar admission, with an additional elapsed cap.
No bearer link, MAC, signed document, or wire field is relaxed.

Tests transfer actual locally routed file chunks across a ten-year forward
and backward calendar correction, verify exact elapsed expiry, exercise
automatic same-epoch renewal with a shortened test lease without another
edit or endpoint registration, and verify download integrity and the existing
revocation/teardown paths. The two focused tests and the 122-test member,
folder and document regression passed. Static analysis clean. No host clock,
production nodes, or release changed.

### Draft causal versions for synchronized presentation preferences

The first bounded causal register and its read-only validated journal
projection are implemented. A logical edit references exact previously
observed admitted signed rows within the same identity group and preference,
not a writer-selected numeric version or calendar ordering. Concurrent edits
converge deterministically; missing ancestors remain pending, and an
incomplete or over-budget graph does not authorize replacement/compaction.
The draft codec is restricted to the two presentation preferences and is
not yet emitted or applied by the production bridge; v1 rules are unchanged.
The remaining durable retention, checkpoint and compatibility gates are
recorded in `doc/DEVICE-PREFERENCE-LOGICAL-VERSIONS.md`.

The 37-test causal-fold/existing-device-sync suite and the actual local
validated group-journal projection/reopen test passed. Static analysis
clean. This is a tested foundation, not complete clock-independent settings
synchronization; no new wire emission, OS clock, production seed or release
changed.

### Retention and registry recreation of draft causal preferences

The existing forward-compatible device-journal compactor already retains
unknown event kinds. An actual compact/reopen test now proves that this
also preserves the causal ancestors of the draft preference rows across
calendar differences. No new compaction exception or admission bypass was
introduced.

The sovereign-authorized registry recreation formerly re-signed all old
bodies unchanged, which would orphan the parent hashes of a causal graph.
For a complete admitted draft graph it now recreates the rows dependency
first, maps each old parent to the exact new signed row, preserves both
concurrent tips and the previously selected value, and retains the original
display dates. Incomplete experimental graphs remain in the retired source
registry and cannot promote themselves to a new root or prevent the ordinary
legacy migration. The normal v1 state path is unchanged. This is not the
long-lived checkpoint/feature activation required for production v2.

The 586-test group-service, device-sync and causal-fold regression passed
(48 existing skipped tests), including actual migration, compacted ancestry,
second-device adoption, and preservation of the legacy preference while an
incomplete draft stays inert. The final two migration/projection tests and
static analysis passed. No production settings emission, clock, seed or
release changed.

### Owner-authorized checkpoint proposals for logical presentation settings

A read-only proposal now binds the exact signed registry manifest, accepted
owner-control set, preference key, complete causal frontier and winning
revision (including its display metadata). It is signed only by the
explicitly provided matching sovereign signer. Verification re-reads the
same active validated group under its mutation lock, recomputes the proposal
and verifies the signature. A preference edit or change in registry
membership invalidates the previous proposal. Clock correction alone does
not change the result. Incomplete graphs cannot produce a proposal.

This is evidence for the next checkpoint design step, not permission to
delete history. No new wire event, persistence, pruning, authority change or
production settings activation was introduced. The 587-test local regression
passed (48 existing skipped tests, including native-only cases). The final
21-test pure fold suite and targeted signed-journal fixture test, including
reopen on a different injected calendar, passed. Static analysis clean.

### Residual local retransmission and maintenance cooldowns

The legacy small-file NACK path now uses the same elapsed retry clock as
the other content retries. Its three-second per-file interval and existing
recipient, consent, expiry and stored-file checks are unchanged. A test of
a normal interrupted transfer verifies that a ten-year forward calendar
correction does not shorten the interval, and a backward correction does
not suppress a permitted continuation after three elapsed seconds.

The local IPC automatic replacement cooldown measures two elapsed minutes
rather than a wall-clock difference. The existing eligible-lane, live-call,
session, lifecycle, same-stack and once-per-stack predicates are unchanged.
This fixes the clock dependency of the cooldown, not all possible causes
of a failed IPC recovery.

An unchanged public Space descriptor's local 25-minute publication
suppression now also uses elapsed time. Forced refresh, changed descriptor
publication and signed carrier validity checks remain unchanged. The
ordinary publication fixture verifies suppression just before the deadline,
refresh exactly at it, and immediate publication when the descriptor changes.

All seven focused tests and static analysis passed. No wall clock,
production seed, authentication rule or release was changed.

### Install-wide automatic update check cadence

The daily automatic release check uses a process-local continuous elapsed
interval. When a local boot marker and continuous uptime are available, the
last check's witness is stored atomically in the existing install preference
record and preserves that interval through a same-boot app restart. It is
bound to the displayed date so an old build's new calendar-only stamp cannot
accidentally inherit the old witness. A validated local elapsed record takes
precedence over profile-legacy calendar migration. No history, identity or
network time query is introduced. Opt-out, manual checking, failed automatic
attempt pacing and the existing legacy/different-boot calendar fallback
remain in place. Time powered off without a trustworthy continuity witness
is not inferred.

62 update/controller tests passed, including the ordinary daily-check flow
after ten-year forward and backward corrections, same-boot reopen, the
different-boot fallback, the no-witness process interval, legacy downgrade,
and the existing opt-out and concurrent response regressions. Static
analysis clean. No actual release feed request or system clock changed.

### Calendar-scheduled Space posts and relative retry deadlines

An explicitly selected publication date remains a calendar date. The
one-minute retry interval for storage or publication failures now measures
continuous elapsed time instead of using that calendar. The scheduler
computes the wait for each job from the two separate remaining intervals
and re-evaluates pending calendars at most a minute later, rather than
sleeping for up to a day on an obsolete wall-date calculation. There is no
periodic network request or early publication of a future post. A live
scheduled sweep rechecks the local calendar after preparing the durable
progress witness and reading the current publication authority. A
correction back to before the date leaves the job pending; existing
publication receipts, membership checks and manual publication semantics
are unchanged.

19 scheduled publication tests passed (one existing native-only case
skipped), including the one-minute backoff under a ten-year forward
correction, backward/forward correction while a future post is queued,
and correction during the durable progress write followed by one normal
publication when due. Static analysis clean. No production network,
system clocks or releases changed.

### Peer nickname revalidation cadence

The six-hour local revalidation of a pinned contact's display nickname now
uses encrypted local same-boot uptime evidence when available. The existing
date is retained for display/legacy records, and the witness is bound to
that exact date so an older build cannot accidentally reuse it for a later
check. Without a usable boot witness the original calendar fallback is
retained, except that a future local check date is now considered stale
rather than suppressing checks for years. No nickname owner record, native
resolver validity rule, contact pin, or authentication decision is changed.
A missing result retains any prior owner-change warning.

16 nickname/mention tests passed, including the ordinary provider
revalidation after ten-year forward/backward corrections and a same-boot
read/reopen, warning retention on unavailable results, and different-boot
and legacy-stamp fallback. Static analysis clean. No real public nickname
lookup, production clock, network seed or release changed.

### Durable download retry age on the same OS boot

The existing 14-day automatic retry age for an explicitly requested file
now has an optional encrypted local elapsed witness, bound to the exact
request or most recent explicit retry date. Normal automatic continuation
does not reset this witness. A recent request can resume after a large
calendar correction and process restart, while an actually elapsed old
request remains parked rather than being reactivated by a backward clock
correction. Only calendar-derived pauses need the periodic calendar
recheck; elapsed-age pauses can be explicitly resumed, preserving the
original request and destination while recording a new retry intent.
Legacy rows and rows without trustworthy same-boot evidence retain the
recoverable calendar fallback, not destructive expiry. No remote
authorization, content verification, cancellation or receipt rule changes.

The OS boot reader is now usable without Flutter; GUI builds keep the
existing Android method-channel fallback, and the headless runtime uses
the native reader. The headless import-closure test exposed a pre-existing
Flutter dependency through the delegation calendar guard; using the pure
boot reader there fixes it. The final closure test passes. This is not an
AOT binary build or physical Android/Windows test.

All 129 download/boot tests in the broad run passed; the sole failure in
that run was the pre-fix headless import-closure test. The final 14 focused
pause, download-restart, uptime and headless-closure tests passed after
the fix, including actual byte-checked download recovery with a ten-year
forward calendar correction and explicit resume of a 15-day-old request
under a ten-year backward correction. The separate 61-test existing
update, nickname, delegation and continuous-clock regression also passed.
Static analysis clean. No real machine clocks, seeds or releases changed.

### Remaining chat maintenance cooldowns and elapsed diagnostics

The two-minute duplicate prompt interval for a normal authorship attestation
request and the hourly local history-retention maintenance cadence now use
the existing continuous retry clock. The prompt still requires the actual
outgoing message, and the original ask/auto/refuse policy and signing
checks remain in place. The retention change concerns only when maintenance
runs: it does not change the selected history retention policy or the
storage deletion predicate.

Unlock/lock phase timings and message-log scan timings now measure elapsed
work, rather than subtracting calendar readings. The debug storage-write
census measures its interval with the continuous elapsed clock, preserving
the existing count and rate fields. Calendar dates in diagnostic records
are unchanged.

46 signature/disappearing-message tests passed, including ordinary duplicate
prompt reception and hourly maintenance on both sides of a ten-year
calendar correction. The debug census measurement/reset test and headless
import-closure test also passed, as did static analysis. No real clock,
remote permission, production node or release changed.

### Serialized durable writes of draft logical presentation preferences

The stand-only writer now observes the full admitted frontier under the
existing group mutation lock, constructs the bounded logical revision,
uses the ordinary signed message writer and checks the committed admitted
result before returning success. Incomplete or over-limit graphs do not
authorize a replacement root. The active device-registry publication
generation is checked throughout. The existing checkpoint proposal
reuses the same validated projection; no new membership, certificate,
signature or retention rule changes.

An actual storage fixture holds the first local write while the next one
arrives under a calendar ten years earlier, then verifies the dependency
and the durable winner. A refused commit cannot become the next edit's
parent; the later ordinary write persists and survives reopening.
Two linked test stores on calendars ten years apart in each direction
exchange admitted journal snapshots, converge on both concurrent tips
and subsequently converge on a write observing both tips. An incomplete
graph remains pending. The final 27 targeted tests and static analysis
passed. This is not active production settings synchronization; compatible
feature activation, durable checkpoint and incoming bridge gates remain.
The real Android and Windows stands were not reachable during this pass.
No live network, system clock, seed or release changed.

### Native LAN UDP link inactivity

Veil's local UDP mesh links no longer measure send inactivity by subtracting
Unix timestamps. The unchanged 60-second cutoff now uses a local monotonic
`Instant`; a successful send refreshes the local observation, and explicit
disconnect still wins. The existing signed beacon timestamp and beacon
validation are unchanged. This is the local link-liveness proxy, not proof
that a remote UDP endpoint is reachable or a new discovery/authentication
rule.

All 82 veil-mesh library tests passed, including the exact idle boundary,
ordinary successful loopback send refreshing the interval, explicit
disconnect and existing beacon/realm tests. This crate was compiled from
the current dependency checkout in a fresh isolated build directory
outside the checkout on the Mac data filesystem; the mounted external
build volume had only 2.2 GiB free. No installed native library, production
seed, OS clock or release changed. The dependency change is committed and
pinned locally; it must be included in a Veil release before a subsequent
xVeil release.

### Native fragment reassembly and mailbox pacing

The native authenticated/anonymous delivery reassembler now takes a typed
local monotonic instant for its existing partial-buffer timeout, rather
than the Unix timestamp used separately by the authenticated-message
validator. The runtime uses the monotonic reader for both fragment paths.
The signed message freshness, recipient/key/signature checks, replay
cache, byte/count limits and eviction ordering remain unchanged.
The same timeout is tested just before and exactly at its boundary.

The mailbox's in-memory per-receiver refill clock now starts with the
local monotonic process interval. Its configured rate, capacity,
accounting and quota checks are unchanged. The calendar clock is still
used for the original durable deposit dates and signed/persisted validity
rules. The ordinary mailbox fixture separates the two clocks and
exercises the configured refill interval under forward/backward
calendar correction.

17 native auth-deliver tests and all 115 mailbox library tests passed;
the full veil-node-runtime library passed cargo check with the updated
dependency APIs. Rust formatting check passed. All verification used a
fresh isolated target outside the checkout, not a previously installed
library. No production node, OS clock or release changed. The new Veil
commit is pinned locally and requires a Veil release before xVeil.

### Native circuit lifecycle

Circuit install and owner activity, origin creation and successful local
handoff, reply linger, rendezvous binding collection and periodic hosted
circuit refresh now use the same process-local monotonic seconds coordinate.
Calendar changes no longer immediately expire an established route or
postpone its ordinary cleanup. The existing durations, per-link capacity,
admission and retirement rules are unchanged. The signed registration
epoch, acceptance checks and blinded descriptor calendar period remain
separate; this is not a change to certificate or wire freshness validation.

A native runtime fixture opens an ordinary local data circuit, runs the
maintenance entry point with calendar values offset in both directions
by two minutes, one hour, one day, one year and ten years, and verifies that
the route remains present and confirmed. Local monotonic expiry still
retires it. The existing admitted-handoff and scheduled reply teardown
regressions also passed. Those three runtime cases used the project's
test-only low-difficulty feature, after stopping the default production
identity-mining test run. All 340 anonymity tests (one ignored) and 16
selected dispatcher circuit tests passed; the default runtime library
and session integration test sources passed cargo check. Rust formatting
and diff checks passed. Builds used the existing isolated target for this
same checkout on the Mac data filesystem; no installed native library,
OS clock, actual remote test device or release was changed.

### Native session activity ordering and legacy rendezvous cleanup

The session memory-budget LRU used calendar milliseconds to choose which
connections to retire. It now uses a registry-local saturating logical
activity sequence. Successful existing handoffs and registrations advance
the order; refused/full handoffs do not. Concurrent observations cannot
overwrite a newer activity mark with an older one. The wall-clock diagnostic
function and connection admission policy are unchanged. The existing shared
send regression now verifies the ordering without advancing the test clock,
including an older registration becoming the most recent session through an
ordinary send. Another fixture verifies exact eviction order and the full
queue behavior. All 26 registry tests passed.

The legacy non-circuit rendezvous registration table now shares the local
monotonic clock already used by the circuit lifecycle. Both registration and
periodic cleanup use that same clock domain, so calendar correction cannot
misorder or prematurely expire entries. The existing retention duration,
boundary, authenticated binding, public-key checks and capacity policies
are unchanged. The actual dispatcher fixture checks the local registration
timestamp and the existing expiry boundary. All 340 anonymity library tests
passed (one existing ignored); two selected dispatcher registration tests
passed. The default runtime library passed cargo check with both changes.
Formatting and diff checks passed. No production node, installed library,
OS time or release was changed; the local Veil commit is pinned below.

### Durable draft presentation checkpoints

The two presentation preference kinds now have a bounded canonical stored
checkpoint representation with a separate owner proof. A stand-only
serialized writer persists that proof through the ordinary device journal,
then re-reads the admitted rows, verifies the current owner-control context
and complete frontier, and checks the owner signature before reporting a
stored checkpoint. A repeated request for the same complete state reuses
the admitted proof. Failed persistence does not report success; a later edit
or membership change leaves the old proof in history but makes it ineligible
as the current checkpoint. Existing compaction retains the draft rows and
their ancestors. A group-specific proof is not copied as a proof of a new
registry during migration.

Two independently clocked linked storage fixtures (ten years ahead/behind)
exchanged an ordinary validated snapshot containing the stored checkpoint.
The test verified readback, failed write, idempotent write, compaction,
service reopen, adoption by the other member, a subsequent edit invalidating
the evidence on both sides, and membership change invalidating the new
proof. The underlying ancestors remain present. The full selected regression
passed 615 tests with 48 existing skips, and final static analysis passed.
This is not production preference synchronization: per-member
acknowledgements, bounded replacement roots and a compatible activation
boundary remain necessary. No system clock, production network or release
changed.

### Physical platform clock probes and Windows fallback

On 2026-12-10 the actual BlackView BV6600Pro (Android 11), Windows 10
(10.0.19045), Windows 11 (10.0.26300), and the macOS host were reachable.
Fresh cross-compiled Veil `veil-util` test executables from the pinned
`fa387ac0` checkout passed the two suspend-clock tests on each of the four
platforms. The Windows executable was built and copied with SHA-256
verification, and the Android native test was run from an isolated
ADB scratch directory. These are OS elapsed-clock probes, not a test of
the complete messenger.

The exact Dart continuous/boot clock reader failed on Windows 11 before
the fix: the lookup of `QueryInterruptTimePrecise` in Kernel32 returned
Windows error 127. A separate read-only diagnostic later confirmed the
same missing export on Windows 10, the presence of `GetTickCount64`, and
successful local boot-environment evidence (32-byte result). The Windows
reader now tries the precise source once, then selects the documented
sleep-inclusive `GetTickCount64` source if the first source is unavailable.
The latter is independent of calendar changes; it is also the source
already used in Veil's native suspension detector. No calendar-derived
fallback or mid-process mixing of boot clock origins is introduced.
See [Microsoft's interrupt-time documentation](https://learn.microsoft.com/en-us/windows/win32/sysinfo/interrupt-time).

A standalone Dart 3.12.0 AOT executable compiled on Windows 11 from the
same production Dart sources and the new `tool/platform_clock_probe.dart`
then passed on both Windows versions (the transferred executable's SHA-256
was verified) and the macOS version passed locally. Record/restart/verify
covered 11 local calendar stamps: reference time and ±2 minutes, ±1 hour,
±1 day, ±1 year, ±10 years. Each recovered a bounded positive same-boot
elapsed age, and a mismatching operation stamp was refused. The Android
probe uses a separate Flutter APK with the actual Dart source and
unmodified `LocalBootClock.kt` BOOT_COUNT bridge. Both phases passed on
distinct process IDs; the reproduced APK from the new build script also
passed both phases. The test APK was uninstalled and the process exit
verified. On Windows 11 the temporary SDK, extracted sources, build
artifacts, scratch stamp, TEMP/TMP/PUB_CACHE were on Y: and the whole
test-owned workspace was verified removed. Windows 10 received only
the test executables, and its test-owned scratch directory was removed.

Reproduce the Dart probe on a supported desktop host with its own
native Dart SDK (use an isolated scratch directory; on Windows 11 use
Y: or Z:):
```sh
dart compile exe -o /path/to/scratch/platform-clock-probe tool/platform_clock_probe.dart
/path/to/scratch/platform-clock-probe record /path/to/scratch/stamp.json
/path/to/scratch/platform-clock-probe verify /path/to/scratch/stamp.json
```
The scratch stamp contains local boot evidence and should not be shared.
The Android-only standalone APK can be built with
`scripts/build-platform-clock-probe-android.sh`; it has the separate
package ID `network.veil.qa.clockplatformprobe`. On an authorized stand,
start it, fully stop that package, start it again and check the two
`XVEIL_CLOCK_PLATFORM` status lines. Then remove only that test package.

The 151-test elapsed-clock/boot-witness/renewal/download regression
passed; the final 25 focused tests and static analysis also passed.
These synthetic calendar stamps do **not** change actual OS wall clocks
or test the complete network protocol at those offsets. No primary xVeil
app/profile, real certificate time, production seed, or release changed.

### Durable per-device presentation checkpoint receipts

A bounded canonical receipt now identifies the exact current stored owner
checkpoint. The sender identity comes only from the existing admitted
journal row. The receipt does not contain a writer-selected version or
calendar timestamp. The projection requires all current linked devices
from the validated control log, excluding the sovereign authority itself.
A member that has not received the full state remains required. Each
stand-only writer revalidates the full graph and owner proof, appends its
own receipt under the existing mutation lock, and uses the same
post-commit readback gates as the checkpoint writer. A repeated receipt
is idempotent. The old v1 settings fold is unchanged.

Two linked storage fixtures at ±10 years verified failed writes,
idempotence, one offline member preventing completion, convergence after
ordinary snapshot delivery, compaction and reopening. A new edit
invalidates prior receipts; adding and removing a device changes the
proof context even when the roster returns to its old members. Old
group-specific evidence is not moved to a recreated registry. All
617 selected causal fold, group-service and device-sync tests passed
(48 existing skips); analyzer clean. These receipts are not a generation
barrier or authority to prune history: later edits remain allowed, and
a verified switch retaining concurrent writes is still required before
production activation. No system clock, device profile, seed or release
was changed.

### Residual video adaptation clock boundary and current native media rerun

The sender video adapter and its transient audio-loss windows now use the
call/media controller's existing elapsed clock even when a measurement
omits its explicit timestamp or a native target is acknowledged before
another sample. The fallback no longer consults the mutable calendar.
Delivery observation and proposal reuse the same recorded decision time.
The existing sample-count-only test/legacy paths and all loss, buffer,
rate, growth, drain, and safety thresholds remain unchanged.

A regression drives two separated ordinary impairment observations through
the default timestamp path in an elapsed coordinate years away from UTC:
an expired observation no longer combines with a fresh one to lower video.
A second fresh observation within the existing interval still does. The
standalone transient window also verifies exact hold and repeat expiry.
All 392 selected adapter/loss/delivery model tests passed (7 existing
skips); the corrected integration selection passed all 1,093 direct/group
call and media controller tests. Static analysis clean.

Rebuilt the actual Veil CLI and embedded FFI from the pinned
`fa387ac0e96ac641c83dd3f185c6a07fb1cc849c` source using locked/offline
dependencies, the same isolated checkout build target, and no compiled-in
seeds. Hidden-volume remained at `580232b`; the previously built synthetic
media library's source subtree and library/WebRTC hashes were verified
unchanged. All four candidate artifacts were SHA-256 verified immediately
before the native test. The real two-process media-clock matrix passed
again on the latest source in 96 seconds: 14 signed calendar offsets on
direct P2P and 14 on the relay, retaining the call id, engine epoch,
new received audio packets, new decoded video frames and fresh native
playout evidence on both devices. Both calls closed. All five owned
relay/worker process IDs and the Flutter test processes exited. No OS
wall clock, real microphone/camera, installed app, production seed or
release was changed. This is real native media with an injected application
wall clock, not signed native credential verification against skewed OS
clocks.

### Local Space receipt and peer-table lifetimes

The six RAM-only Space and content receipt/proof tables now measure their
existing retention intervals using a continuous local elapsed clock,
including time spent suspended where the platform supports it. A calendar
correction no longer prematurely drops confirmations or postpones cleanup.
The 24-hour proof interval and 10-minute pending content interval, map
bounds, current membership checks, signed calendar dates, and wire-level
freshness checks are unchanged.

The advisory peer-table cache also measures its unchanged three-second
refresh interval using elapsed time. A backward calendar correction no
longer keeps an old peer-table view pinned, and a forward correction no
longer needlessly adds a native query to the message send path.

Ordinary sync/receipt tests retained holder observations at fixed elapsed
time across calendar offsets of ±2 minutes, ±1 hour, ±1 day, ±365 days and
±3650 days. Exact local proof and content-request retention boundaries
were checked independently of the calendar. The peer-table test retained
a cached reading across ±3650-day corrections, refreshed at 3000 ms, and
still avoided a query per send. All 559 selected group-service and Space
observability tests passed (48 existing skips); static analysis clean.
Only the injected application clocks were changed, not OS time or
production data. The tests do not establish independence of signed
remote request validity from absolute time.

### Direct call journal duration after a calendar correction

The direct call FSM records the first successful local media start in
its existing elapsed clock as well as preserving the independent calendar
date. The terminal snapshot carries the elapsed media duration before
the call slot is cleared; the journal records that duration rather than
subtracting calendar dates. Setup/ringing time is still excluded, route
replacement does not reset the first media-start observation, and the
journal's existing storage and sync schema remains unchanged.

The real call FSM and actual journal recorder/storage fixtures passed 22
startup/termination cases: successful media and failed startup, without
a correction and with ±2 minutes, ±1 hour, ±1 day, ±365 days and ±3650
days. Successful calls retain the original calendar start date, the
actual calendar end date in the terminal snapshot, and five seconds of
media duration independently of the calendar movement. Failed media
startup retains zero talk time. All 679 selected direct call FSM,
journal, storage, sync and screen tests passed; static analysis clean.
No OS clock, production data or release was changed.

### Durable remembered peer order

The local bootstrap address shortcut now uses the order of successful
snapshot observations in the existing persisted list, not the calendar
metadata of those observations. A current observation moves the address
to the front, with deduplication and the existing twelve-address bound.
A legacy list is already stored newest-first and is read in that order;
no format conversion or change in the handshake, discovery network,
identity checks, or dial budget is required.

Container round-trip tests started from a full pre-existing legacy list
and applied ordinary live snapshots after ±2 minutes, ±1 hour, ±1 day,
±365 days and ±3650 days, followed by another write after a clock
correction. Verified the most recent observations survive in the bounded
cache, earlier observations retain their calendar metadata, and the
persistent read keeps the order. All 65 selected remembered-peer,
embedded-node, bootstrap and stack teardown tests passed. Static
analysis clean. These are local persistence/configuration tests, not
live seed discovery against different OS clocks.

### Storage compaction offer cadence

The advisory compaction reminder records its displayed calendar date and
same-boot elapsed evidence as one encrypted local settings value. During
the same OS boot, including an application restart, the configured
interval is measured by that elapsed evidence. No extra write can land
in a different active identity after the clock lookup; the existing
identity lease is checked on the async paths. This value is not on the
device-sync or archive allowlists. Legacy numeric stamps are readable.
Without matching boot evidence the calendar remains a fallback; a future
stamp no longer suppresses an advisory offer for years. That can give an
earlier reminder after a reboot, but does not authorize a compaction.

Controller/storage tests reopened the same profile with a new provider
container, verified the exact three-day elapsed boundary with ±2 minutes,
±1 hour, ±1 day, ±365 days and ±3650 days of calendar movement, kept the
original display timestamp, and verified the legacy and different-boot
fallback. All 76 selected compaction policy, settings, scope, dialog and
route tests passed; analyzer clean. No compaction operation, actual OS
clock, user profile or release was changed.

### Diagnostic stand wait budgets and current combined regression

The debug-only readiness, unlock-completion, content-offer polling,
post-compaction readiness and UI semantics waiting loops no longer compare
wall-clock deadlines. Their original budgets and content retry intervals
are measured with the continuous elapsed clock. Access/feature gates and
the application protocol are unchanged. This prevents the test driver
itself from producing an early timeout or postponing its next poll after
a wall-clock correction. All 56 selected diagnostic hook, UI driver and
elapsed-clock tests passed; analyzer clean. The clock reader tests
exercise the elapsed fallback; the adjacent hook tests do not drive
actual OS-calendar movement in those individual loops.

A combined current-source regression selected clock-related test names
across 49 unit-test candidate files and passed 347 tests (no skips).
This is an additional targeted convergence check, not a whole-repository
test run. The call-journal and receipt/cache changes also have the
broader individual suites recorded above.

Verified both clean dependency checkouts at Veil
`fa387ac0e96ac641c83dd3f185c6a07fb1cc849c` and hidden-volume
`580232baeac6d2c5cf6a7885f1ab8244bae87489`, and all four prior
native artifact SHA-256 values immediately before re-running the real
local-relay signaling and file stands from the current Dart source.
Both tests completed successfully in 122 seconds. The signaling test
passed all 14 signed offsets with exactly-once acknowledged text in
both directions and audio/video ringing and cancellation (29 messages
and 29 signaling exchanges including the reference). The separate
process file stand passed all 29 transfers of 256 KiB with exact byte
comparison. All eight owned relay/worker PIDs exited; no matching
test process remained. These tests inject application calendar values,
not actual OS calendar values; the preceding native media and physical
platform clock-reader tests remain separate evidence.

The remaining signed lifetime policies (including group-call freshness
and native credentials) still need trustworthy absolute-time evidence;
this combined run does not satisfy independent OS-clock verification
of those policies. Draft causal presentation settings remain inactive.
No production deployment or release was performed.

### Dual clock bound on device admission read caches

The three existing local device-journal read caches (membership, owner,
announced master address) retain the original 30-second wall-clock
invalidation, including backward correction, and now also have a
continuous elapsed-age upper bound. An unchanged or slow calendar does
not prolong their lifetime. This evidence is process-local, not a signed
timestamp. All existing journal verification, current generation checks,
explicit invalidation and per-request revocation checks remain unchanged.

Ordinary queries against the same valid fixture show that all three
cached reads are reused at 30000 elapsed milliseconds and reread at
30001 even when the calendar is fixed. Independently changing the
calendar by ±2 minutes, ±1 hour, ±1 day, ±365 days and ±3650 days still
refreshes each cached read. The existing high-query-volume and
calendar/mutation-counter regressions also pass.
All 595 selected group-service and device-sync tests passed (48 existing
skips); static analysis clean. No change to the actual OS clock,
production node or release.

### Call reply-device hint and local attachment inventory age

The bounded in-memory call reply-device routing hint now uses the
messaging service's elapsed retry clock for its existing six-hour
lifetime. Calendar correction does not discard an otherwise applicable
hint or keep it alive too long. The hint still requires a matching
contact identity, call, and currently admitted physical route; identity
fallback and all certificate/consent rules are unchanged. The local API
attachment inventory's existing refresh and retry floor also use
continuous elapsed time, with the existing reference lookup unchanged.

Ordinary health-control sends through the real messaging service retain
their chosen device route at every ±2-minute, ±1-hour, ±1-day,
±365-day and ±3650-day correction, including the exact six-hour
elapsed boundary; the next millisecond returns to the identity route.
A normal local inventory update is read after the existing 30-second
refresh interval. All 745 selected realtime control, call service and
attachment tests passed; analyzer clean.

Reverified the current native Veil/hidden-volume source pins and all four
native artifact hashes before re-running the two-process synthetic
media stand. It passed in 93 seconds, with all 28 route/clock-offset
combinations retaining the call and engine epoch, fresh audio packet
reception, decoded remote video and native playout evidence. All five
owned relay/worker PIDs and test processes exited. This is application
calendar injection, not native signed-credential verification against
skewed system clocks. No actual OS calendar, production node or release
changed.

### Remembered discovery addresses scoped to the boot configuration

The shortcut now reads and writes an encrypted identity-local bounded
cache for the exact build network, effective rendezvous name, exact key
and default compatibility mode selected at boot. Different names or
keys cannot reuse another scope's shortcut. The scope is an opaque
local digest; neither it nor its key inputs are logged or transferred.
The running node keeps its original scope even if settings are edited
before its next restart. An unreadable rendezvous setting does not
select or write the default shortcut.

This introduces a scoped v2 settings record (four scopes, twelve
addresses per scope) with observation-order eviction; the earlier
uncorrelated `peers:remembered` list is left untouched but not attributed
to any new scope. A one-time rediscovery from the configured methods
may therefore be needed on upgrade. Explicitly configured addresses,
native handshake authorization and the user-selected discovery policies
are unchanged: a rendezvous namespace is not transport membership or
an authenticated network isolation guarantee.

Tests verify names, exact keys (including a trailing space), returning
to a prior scope, bounded old-scope eviction with a decreasing wall
clock, the ten signed clock corrections within a scope, unscoped
migration and the in-flight snapshot retaining its boot scope.
All 160 selected cache, stack lifecycle, bootstrap and settings tests
passed, including Android/Windows/macOS settings widget variants.
Static analysis clean. With current provenance-checked native libraries
the named/keyed deferred boot and the 14-offset real local-relay
message/ringing stand both passed in 69 seconds. The three owned relay
PIDs and test processes exited. No public lookup/announcement, production
deployment, new OS-clock modification, or release was performed.

### Runtime and archive crash cleanup without calendar-age decisions

The existing read-only Windows kernel process probe is now used alongside
the POSIX liveness reader by both local cleanup paths. A confirmed exited
owner, not a file's apparent calendar age, is the desktop reclaim
criterion. Both paths repeat the owner observation before deletion;
existing ownership/marker and archive inventory/object-identity checks
remain in effect. Unknown liveness leaves the directory untouched.
Native temporary directories without a known owner likewise no longer
get recursively removed by xVeil solely because their calendar mtime looks
old. The original owner/OS cleanup remains available; legacy unidentified
orphans may require explicit maintenance. The marker heartbeat is
retained for compatibility, not treated as evidence of process exit.

All 92 selected runtime/lease/ownership, archive-spool, Windows process
and VPN lifecycle, and stack teardown tests passed; analyzer clean.
Temporary fixtures cover old/future mtime metadata at the five requested
offset magnitudes, unknown process observations, and confirmed owner exit.

Compiled the standalone `tool/process_liveness_probe.dart` with the
actual production liveness sources on macOS and Windows 11 using the
locked ffi/meta/win32 package sources. The Windows artifact was transferred
to Windows 10 and SHA-256 checked before execution. All three actual
platforms recognized their current process, an ordinary owned running
child, that same child's confirmed exit and an invalid PID. On Windows
11 the workspace, SDK, TEMP/TMP/PUB_CACHE and output were all on Y:,
with more than 2 GiB free verified before creating the workspace.
Both Windows scratch directories were removed and explicit process
enumeration verified the probe executables were no longer running.
The macOS parent and child also exited. No real user directory, OS clock,
installed app, production node or release was changed.

### Native embedded scratch follows the host runtime owner

Veil now derives the deferred-init scratch parent from the local admin
endpoint anchor on desktop as well as mobile. The authenticated loopback
TCP endpoint already supplies the runtime directory explicitly, so the
same rule applies there without changing the FFI ABI. Native scratch is
still created exclusively with the existing private temporary-directory
mechanism; no process-wide environment mutation, wall-clock name or
new authority is introduced. A standalone CLI or bare relative endpoint
without an explicit parent retains its platform temporary directory.

Consequently, new app boots keep the native scratch child under the
existing host runtime lease. Graceful stop releases that child; crash
cleanup can reclaim the app-owned parent using confirmed owner exit
instead of calendar age. Old unowned native directories remain subject
to the conservative behavior documented above.

Pinned local Veil revision `7385fb14bf82a6cbfce0c6ca70cb055459aa5583`.
The three selected native deferred lifecycle tests passed (one previously
ignored test); the live authenticated TCP test checked the exact child
during node lifetime and its removal on stop. Rebuilt the CLI and
embedded FFI from that clean checkout, locked/offline, with
`allow-empty-seeds` and the matching existing features. Verified SHA-256
for both rebuilt binaries and unchanged hidden-volume/media artifacts.
The macOS native Unix-endpoint test checks the same child ownership
and stop cleanup; it and the 14-offset local-relay message/ringing stand
passed in 74 seconds. The 38 Dart lease/teardown tests passed and static
analysis is clean. All three test-owned relay PIDs and Flutter test
processes exited. The TCP test runs on macOS, not the actual Windows
native library; the earlier actual Windows process-liveness probe remains
separate evidence. No OS clock, installed app or production seed
changed; dependency and app commits remain local, not released.

### Requester-side public feed object reassembly

The local pending public-feed object table now measures its existing
two-minute retention interval with a continuous elapsed clock. Chunk
receipt prunes only this local table, not the holder-side calendar
quota/replay tables. In particular, merely receiving chunks during a
temporary correction no longer advances the durable signed-event
timestamp counter. Request signatures and calendar validity, holder
authorization, chunk identity/hash checks, and holder quota/replay
policies remain unchanged.

An ordinary published feed is requested, retrieved and fully verified
through the actual group-service transport for each ±2-minute, ±1-hour,
±1-day, ±365-day and ±3650-day calendar correction during chunk receipt.
The calendar is restored before signed verification, so the test does
not bypass or qualify signed calendar checks. The exact local elapsed
retention boundary still works, a later expired object is discarded,
and an ordinary fresh fetch succeeds. Static analysis clean.
All 584 selected group-service, public-feed, discovery and observability
tests passed (48 existing skips). No system clock or release changed.

### Holder-side public feed and media service intervals

The two process-local request quota tables now replenish and prune their
existing two-minute windows using the same continuous elapsed clock as
pending feed reassembly. A calendar correction no longer prolongs or
shortens the local service interval. Request counts, map bounds, signed
calendar validity, media authorization and replay retention remain
unchanged. This is not a change to publication or grant validity.

The ordinary feed fixture keeps the holder calendar stationary while
advancing elapsed time, verifies the existing budget at the exact interval
boundary, and successfully fetches a fresh feed after the next interval.
The earlier ten correction cases and normal public-media grant test also
passed. All 584 selected group-service, public-feed, discovery and
observability tests passed (48 existing skips); static analysis clean.
No OS clock, installed app, production network or release changed.

### Mobile picker cache maintenance

Mobile attachment re-offers can still need the local file_picker copy
after an app restart. The startup sweep now uses a bounded local cache
observation index and same-boot elapsed evidence, rather than
subtracting the copy's filesystem date from the current calendar.
Legacy/unobserved copies start a fresh observation; corrupt/missing boot
evidence cannot prove old age, and a changed snapshot starts a new
interval. Age eviction remains 24 hours after the first established
observation. Filesystem metadata identifies a snapshot but is not an
elapsed-age measurement. The index lives inside the disposable picker
cache, contains bounded hashes and local boot stamps rather than raw
file names or profile IDs, and keeps only surviving observed entries.

The independent 512 MiB byte-pressure cap remains. Pressure eviction
prefers longer-observed copies and, in the absence of an age difference,
larger copies to evict fewer entries. This fallback does not use wall
dates for chronological ordering. The desktop still picks in place and
does not run this sweep. No change to authorization or transfer policy.

The real-filesystem fixtures set the attachment and (on POSIX) top-level
cache-directory dates to the requested signed offsets. A first sweep
keeps every ordinary copy; the same boot retains those copies until the
exact elapsed boundary despite those dates. Separate cases verify a
changed copy, an unknown/replaced boot marker and pressure cleanup.
The tests never modify host time or real user files.
All 178 selected cache, boot-clock, resend/dedup, file download/recovery,
runtime and archive maintenance tests passed (including the 14 signed
offsets for ordinary file transfer and recovery); analyzer clean. The
separate five-case cache suite also passed. ADB listed no connected
device, so the mobile startup path was not exercised on Android in
this cycle. The Flutter test process exited; no app instance was started
or installed. No production deployment or release.

### Local direct-chat history retention by observed original-post age

The local retention-days setting now gives each newly stored post a
local-only boot/elapsed observation of its existing original post date.
The age already indicated by that date at local publication is preserved,
and subsequent progression uses elapsed time when the observation and
current boot match. Edits, status/file updates and the original date in
the UI do not restart the age. The same strictly-before retention cutoff,
tombstone, edit-history scrub and attachment cleanup are retained. The
witness is additive in the private stored post, not a Message, LogEvent
or peer event field; deleting the post removes the observation from the
fold and the rewritten row.

Direct OS boot evidence is read synchronously, and the GUI preloads
Android's optional local boot marker before exposing storage. An initial
asynchronous-probe variant failed two existing append/clear turn-order
tests and was removed; both tests pass with the synchronous publication
path. There is a process-only elapsed fallback if no boot witness exists.
Old records, a different boot with no matching observation, and
unavailable observations retain the old calendar retention policy. The
initial historical age is not evidence of remote absolute time. Exact
age across power-off and the separately agreed disappearing-message
policy are not addressed by this change; explicit calendar cutoff and
the shared expiry/admission rules remain unchanged.

The same original-post fixture passed with the in-memory backend and a
real worker-backed native hidden-volume belonging only to the test:
14 signed corrections, ordinary local/positioned/prepared posts, old
import and edit, close/reopen, exact elapsed boundary and forensic
removal. The separate test also verifies the original calendar fallback
and explicit-date prune. All ten selected tests including native
256-row publication/failure recovery, positioned append/maintenance and
large-post fragmentation passed using the provenance-checked
`580232b` hidden-volume artifact. The adjacent 414 storage, batching,
scrub, disappearing-policy, read-state and own-device history tests
passed; the newly added test fixture's initial missing import was
corrected and the native/focused selection rerun. The subsequent
startup/boot-clock/retention selection passed 48 tests (one native-only
skip); static analysis clean. All test processes exited. ADB listed
no device, so Android GUI boot-marker preloading was not verified on
physical hardware in this cycle. No host clock, production installation,
network or release changed.

### Local media playback order and clock-generated identifiers

The identity-local library now stores an additive playback sequence with
each resume mark. The history filter and the existing 1000-mark size
cap use this order, including after reopen. Older v1 calendar-only rows
remain readable and rank before newly observed writes; their original
relative calendar ordering is retained. A bounded rebase of the local
sequence preserves order and dates near the exact JSON integer limit.
Local import and playback display dates remain the actual wall reading,
including valid pre-epoch dates. No peer protocol or authorization
change. Newly configured folder pairs and newly made custom themes use
UUIDs instead of a wall-derived key; existing persisted IDs and the
existing pair-admission/identity guards remain valid.

The repository fixture fills the legacy history to its existing cap,
records ordinary playbacks at all 14 signed offsets, reopens, updates
an existing track, and retains the actual dates and resume positions.
The separate fixture checks sequence rebase, the history UI checks
recency after rollback, and folder/theme UI checks distinct durable IDs.
The complete selected 68-test media-library, folder registry/screen and
theme suite passed; analyzer clean.

### Release readiness audit at the end of this clock iteration

Read-only GitHub verification on 2026-12-10:
- xVeil's last stable release is v0.13.131; the newest listed candidate
  is v0.13.131-rc.48064681934. The remote main was `61c0be2f8`;
  the current branch and its subsequent clock work are local.
- Hidden-volume v2.8.0 resolves to the exact currently pinned
  `580232baeac6d2c5cf6a7885f1ab8244bae87489` and has its release
  artifact set. No hidden-volume source change in this iteration.
- Veil's last published release is v0.11.63 at `d50013b6708287f42cc58136458ada604da0e95c`.
  Remote main was `117554bc3a5c88504cabe220b78fe82f7c90d5a2`.
  The local app pins `7385fb14bf82a6cbfce0c6ca70cb055459aa5583`,
  21 commits after the published tag. This exact dependency must be
  released and pinned to its verified released artifacts before an xVeil
  candidate or stable release under AGENTS.md. A version increment,
  candidate build, mixed-generation client/seed qualification on an
  isolated testnet, and platform release/upgrade checks remain.

The protocol calendar validity of signed credentials, signed freshness
policies and Nostr/TLS is intentionally still enforced. Permanent named
and keyed rendezvous has a legacy compatibility option, but a current
mixed-version deployment/result must be verified rather than assumed.
Exact expiry across power-off without trustworthy time evidence is not
established. Shared disappearing-post policy and causal presentation
preference generation-transition/compatibility gates remain separate
protocol work. Do not describe this candidate as entirely independent
of absolute time. The local folder comparison still treats mtime and
size as version hints; reliable content reconciliation across repeated
filesystem dates is a remaining non-protocol correctness item.
No push, release, or production seed update in this iteration.

Final current-source native smoke: before running, both clean submodule
pins and all four existing local artifact SHA-256 values were rechecked.
The real local-relay signaling and independent-process file stands
completed successfully in 117 seconds: 14 signed offsets, 29 acknowledged
exact-once text exchanges and 29 audio/video ring/cancel signaling
exchanges including the reference, plus 29 bidirectional 256 KiB
transfers with exact byte comparison. All eight stand-owned relay and
worker PIDs and the Flutter test processes exited. These are injected
application clock offsets over real native transport; native/OS clocks
were not independently shifted. No production rollout or release.

### Local folder version reconciliation after clock corrections

The folder mirror now checks retained immutable content manifests instead
of treating file size and modification time as proof of unchanged bytes
after a clock discontinuity, a new engine instance, or the 24-hour
continuous-elapsed audit interval. It also checks equal-size tracked
local copies before reconciling changed or missing remote content.
Unchanged verified bytes update the local metadata hint without uploading;
different bytes take the normal edit/conflict path. A missing or failed
proof defers that file alone and reports the issue. Additional verification
is bounded per pass (512 files or 512 MiB, allowing one larger file),
with follow-up slices and retries, without changing the persisted schema
or the native path/publication checks. Conflict answers select the
requested operation explicitly rather than synthesizing a timestamp;
failed operations with both versions still present retain the answer
and original base until the chosen operation succeeds.

Validation: 85 planner/engine/store/scheduler tests passed, including
14 signed clock offsets, restart, elapsed periodic check, same-size
edits, conflicts, failed operations and deferred slices. Selected native
folder/cloud/UI regression run: 232 passed, one pre-existing skip and
one expectation tied to the former same-date repair behavior. Updated
that expectation to require a new verified cloud revision for edited
bytes, while unchanged repair/missing-content cases remain unchanged.
All 31 adapter tests then passed against the SHA-256-verified native SDK
at the exact clean dependency pins. Final combined rerun: 318 passed,
one pre-existing skip, zero failures. Static analysis passed.
No platform clock changes, protocol/schema changes, release or production
rollout in this cycle.

The periodic audit is a fallback, not instantaneous detection of a
clock change entirely between scans. Legacy rows without retained
manifests may need independent recovery before content can be confirmed.
File identity/version validation remains subject to the filesystem's
available evidence; this is not proof of atomic consistency across
arbitrary concurrent writes. Signed certificate validity and
freshness/expiry policy are unchanged.

### Local timed notification policy for groups and Spaces

A newly selected local notification mute now measures its requested interval
using continuous elapsed time. The old calendar end date is retained in the
encrypted preference and in the existing device-sync payload. When local
boot evidence is available, its elapsed age also survives an application
restart within that boot. The active policy cannot be prolonged or shortened
by a calendar correction during that interval. A corrected local display
date describes the remaining duration; the stored original date is not
rewritten. The forever setting continues to last until explicitly cleared.
Local boot evidence is never published in the group notification journal.
Duplicate mirrors of the same legacy preference do not reset a measured
interval; distinct mirrored values keep the existing v1 calendar semantics.
This concerns notification presentation only, not group posting rights.

Three new service regressions cover the 14 signed offsets, same-boot
reopen (including after expiration), missing boot evidence, unchanged
legacy mirroring and cancellation before persistence during identity
shutdown. The existing two group service regressions and 175 notification,
UI and API regressions passed (180 total); static analysis clean.
No wire format, native dependency or OS clock changes. A different boot
without trustworthy continuity still falls back to the stored date.
The analogous private-chat timed mute and synchronization of duration
across independently clocked devices are not covered by this cycle.

### Local timed notification policy for private chats

A local finite contact mute now carries its original calendar end/mode and
device-local elapsed observation in the encrypted contact row. The
notification decision and menu/list presentation use the elapsed duration
when the same boot (or process-local fallback) supplies continuity.
Explicit reselection captures a fresh duration; unrelated contact edits and
identical mirrored snapshots retain the observation, while a distinct
mirrored mute discards it and continues to use the legacy interpretation.
The portable contact preferences payload and archive projection retain the
existing calendar deadline and never include the local boot observation.
Relationship and disappearing-message settings are unaffected.

The new fixture exercised actual MessagingService preference writes,
fake and verified native hidden-volume persistence, all 14 signed clock
offsets, same-boot reopen, expiry/reopen, legacy/different-boot fallback,
explicit reselection and mode/date binding. The broader storage,
retention, consent, UI/notification regression run passed 274 tests, and
94 preference/merge/archive tests (including the five new tests) passed.
Static analysis clean. No system clock changes, protocol changes, seed
deployment or release. As with group notification settings, cross-device
duration synchronization and continuity across unrelated boots without
reliable time evidence are not established.

### Opaque fresh group and device-history transfer identities

Explicit full-history re-seeds, linked-device sync questions and their
batched responses, and repeat group-clear questions used calendar-derived
salts. A restart restoring the same calendar reading and the same unchanged
bundle could recreate an old transfer identity. They now use independent
128-bit random opaque values. These fields are not timestamps or grants.
The normal unchanged snapshot/delta and ordinary group sync request remain
content-keyed; no additional freshness is introduced into their replay
deduplication. The receiving paths consume neither the former integer salts
nor the new strings as authority; legacy numeric request and response salts
were exercised with the ordinary linked-device sync fixtures.

44 selected group-service regressions passed (three existing environment
skips), including new tests of unchanged re-seed across two independently
reopened service instances at each of the 14 offsets plus the reference,
fresh linked-device request and batch-response identities, ordinary
stable snapshots and repeated local clear questions. Static analysis clean.
The verified existing native artifacts at the clean dependency pins ran
the isolated three-worker linked-device history stand in 68 seconds:
all 14 application-clock offsets, 29 unique messages across three
participants, and the subsequent cold history check passed. All stand
worker and relay processes exited. This is independent application clock
injection over actual native transport, not independent OS clocks or new
signed certificate validity policy. No dependency change or release.

### Local large-history-media choice

The one-time device-link option for large history attachments now stores a
versioned local elapsed observation and measures its fixed 24-hour window
against the same boot/process evidence used for local history age. Forward
or backward wall-clock corrections cannot change the measured window.
Same-boot application restart retains the remaining interval. If continuity
is unavailable on another boot, the ordinary size/download policy applies
instead of creating another 24 hours. Selecting the option again starts a
new interval; explicitly leaving it off clears the old choice. Legacy
numeric values remain readable with a conservative maximum 24-hour
remaining calendar interval; they cannot establish elapsed continuity.
An older reader encountering the new local record falls back to ordinary
download policy. No wire format, membership, content authorization or
signed history-expiry predicate changed.

Two new tests exercise the actual mirrored-message/download decision over
all 14 clock offsets, same-boot service reopen, exact 24-hour boundary,
normal small downloads after expiry, different-boot fallback, a new local
selection, opt-out, and malformed/legacy values. The selected device
sync, own-history, backfill, linking, and settings-screen regression ran
287 tests with zero failures in 60 seconds; analyzer clean. No OS clock
changes, native dependency changes, production seed changes or release.

### Retained-memory review of accumulated clock work

Reviewed the clock-related changes since xVeil `61c0be2f8` (86 local
commits through `43b0149ee`) and the Veil pin changes since
`117554bc`, focusing on added persistent-in-RAM collections, their
ownership and their existing limits. Four concrete xVeil costs were
reduced:

- Local history age no longer maintains a second all-message hash map.
  The original log-location entry carries a compact local clock selector
  and two integers where continuity is available. An old boot uses one
  shared immutable unavailable-witness sentinel; neither mode retains
  another per-message copy of the boot marker. The first observation's
  precedence, disk metadata, and retention behavior are unchanged.
- Read-after showing scopes retain signed 64-bit triples (24 bytes per
  entry of the packed payload, plus container/key overhead), rather than
  a map and record object per entry. The existing 64-entry per-scope
  limit and exact local elapsed starts are preserved. Number of scopes
  still follows the conversations/channels observed, not a global byte
  quota; active visibility evidence is not evicted just to save memory.
- Folder-sync deferred version checks use one packed exact UTF-16 path
  buffer per pair, expanded only for an active pass. The inactive
  retained buffer budget is 8 MiB (one current oversized pair may finish
  within the existing base/scan limits); 256 anchors remains the
  count ceiling. Evicting a hint also evicts its anchor and requires a
  fresh full audit, never acceptance of an unverified file. An
  incremental pass whose anchor was evicted during I/O cannot install a
  replacement full anchor. Quiet passes sort only candidates requiring
  proof, not the whole base. Under extreme interleaving of pairs with
  queues larger than the cache budget an audit may be repeated; the
  limits balance retained memory against this additional work.
- Last-seen display and elapsed write throttling now share one bounded
  4096-peer advisory cache. Eviction uses the existing persisted date
  when the peer is next inspected; no delivery or authorization state is
  evicted. The cache also releases its retained keys on teardown.

Other inspected limits: pending direct-call confirmations (16),
boot-local host-deadline evidence (512), group notification deadline
cache (1024), remembered discovery scopes (4 x 12), frame deduplication
(4096), and draft causal preference fold (4096 records per key, inactive
production bridge). Transient outbox deadline entries follow actual
pending rows/in-flight publication and are reconciled on authoritative
queue snapshots; timer/participant and serialized operation collections
release completed work. The native clock pin diff mostly replaces time
coordinates in existing state, with only bounded rendezvous-vector
additions observed in its new collection declarations. No new native
dependency changes in this memory pass. Fresh transfer salts are
32-character values replacing existing timestamp salts; the digest and
dedup key widths and the ordinary stable snapshot path are unchanged.

Validation: 296 combined storage, native folder adapter, notification,
device-sync, direct-chat and folder tests passed. The 35-test folder
engine suite also passed after adding the concurrent eviction regression,
and six selected GroupService read/showing/mute regressions passed.
Static analysis clean. Tests exercise retained observation continuity,
same-size file edits, Unicode deferred paths, bounded peer cache
eviction, and active showing scope isolation. These are structural
memory reductions and functional regressions, not a measured RSS or
long-duration heap profile on the physical Android/Windows stands.
No production deployment, push or release.

### Native cold DHT cache age

The cold-tier maintenance previously applied the storage backend's calendar
insertion-date cutoff before consulting the existing monotonic first-seen
index. For a record whose local elapsed age was already established, that
could discard fresh cached data when the wall clock stepped forward.
Veil now applies the backend insertion-date filter only to rows without
a retained first-seen witness, and uses the existing elapsed first-seen
sweep for tracked rows. No new per-key memory collection, on-disk format,
signed-value predicate, authenticated lifetime or byte-cap policy was
introduced. Backend fallback remains for legacy/untracked rows; a restored
calendar age that cannot be represented as an Instant is not treated as
a new authoritative fresh observation. Independent power-off/boot age
and the backend's wall-based capacity ordering are separate issues.

Veil `60989013dda38e56a46e5663a8f832337a076a0b` passed the complete
233-test veil-dht library suite with the actual rocksdb-cold feature,
including new tracked-versus-backend age and value-expiry tests and
real RocksDB filtered age cleanup. CLI and embedded FFI rebuilt together
from this clean pin with allow-empty-seeds and the stand's node-embedded
and packet-tunnel features; the unchanged hidden-volume/media artifacts
were checked against their prior hashes and all four current artifact
hashes were recorded. The real isolated native application-clock
signaling/text stand passed all fourteen offsets in 70 seconds.
All stand processes exited. This is a native transport/application-clock
test, not a change to the host OS clock or evidence of absolute
independence for signed certificate dates after a cold boot.
No push, release or seed deployment.

### Local fragment buffers and group document refresh after suspend

Both fragment accumulators use the existing sleep-inclusive local elapsed
clock (with monotonic fallback), instead of wall time in the legacy helper
and a plain Stopwatch in the active large-frame buffer. An incomplete
payload's inactivity age is evaluated on the next fragment, as before;
active completed-payload leases still retain their charge until the
durable handler releases them. The same elapsed sample is reused across
the whole per-fragment expiry pass and the slot update, avoiding one
native clock read per pending set. There is no new retained collection,
larger byte limit, or per-fragment timer. The group document lookup's
local refresh cadence also accounts for device suspend; the existing
three-second unresolved and sixty-second held-document intervals and
all authorization and certificate checks remain unchanged.

Validation: 45 tests passed across the fragment, large-frame, document
refresh and continuous elapsed clock suites. Deterministic tests advance
the sleep-inclusive clock without advancing the fallback, verify expiry
and charge accounting, preserve active leases, and request a document
refresh on the first lookup after long suspend. Static analysis clean.
These are local clock simulations, not actual OS clock or suspend tests.
No push, release or seed deployment.

### Native persisted route-cache restore

The optional route-cache snapshot previously judged its configured maximum
age solely from the file's calendar mtime, deleting the entire snapshot on
a large clock correction. It now records one local, sleep-inclusive uptime
observation and a domain-separated hash of the OS boot identifier in the
first existing route row, as part of the same atomic snapshot write. A
matching same-boot observation controls the existing age limit; no signed
timestamp, credential validity, route authentication, TTL, or cap is changed.
The restored routes remain stale advisory hints. Legacy readers can still
read the original array of entries and ignore the additional local field.
Without valid matching boot evidence (including after an actual reboot),
the original conservative mtime check applies; the Android kernel can
restrict its boot ID, and unsupported Windows boot queries also fall back.
There is no new per-route in-memory state or extra sidecar. Streaming read
avoids keeping a complete input string alongside the decoded route vector
and skips allocation of the remaining route vector when the first record
already establishes that the snapshot is stale.

Veil feda44344b580d087e85e6d8278ac5365197f5bd passed all 82 veil-util tests on macOS, including
an actual native boot-marker/uptime read, and five route-snapshot tests.
Coverage includes the signed offset magnitudes up to ten years, the exact
elapsed-age boundary, different/missing/regressed boot evidence, legacy and
invalid metadata, durable reopen, and the actual native flusher and reader
with a disposable snapshot's mtime set one year back. The boot helper
cross-check compiled for x86_64-pc-windows-gnu and aarch64-linux-android.
These are macOS native and simulated-calendar tests; the Windows and Android
native boot reader has only been cross-checked in this iteration, and no
system clock was changed. The previously built CLI/FFI artifact manifest
still names the earlier Veil pin; rebuild and verify both before the next
binary-backed stand. No push, release or seed deployment.

### Independent cold DHT capacity order

The disk-tier entry/byte-cap victim selection used the wall-second insertion
index. A backward calendar step could make a new entry older than existing
ones; same-second inserts were ordered by key instead of actual insertion.
The RocksDB backend now maintains a separate local, persistent insertion
sequence, advancing only when the value and all index changes commit.
The sequence selects the victim for both entry-cap admission and independent
capacity eviction. This does not replace the original calendar age index,
the earlier elapsed first-seen sweep, signed-value checks, or quota limits.
An overwrite moves that entry to the newest sequence; removal, expiry and
capacity eviction delete its order metadata in the same batch.

The existing reverse-map column family is reused: an eight-byte optional
reverse suffix and a 72-byte key (empty value) encode each local order slot.
Its reserved full-key-length prefix makes the ordered range disjoint from
ordinary 32-byte keys, even with a shared prefix; no additional column
family, per-key RAM map, or cache/memtable budget is introduced. The raw
metadata overhead is 80 bytes per record before block encoding and database
overhead, plus write/read work within the existing RocksDB budgets. This
is a structural memory assessment, not an RSS measurement. Migration is
bounded to 512 write operations per order-repair batch; ordinary writes
still use one durable batch. The legacy reverse prefix and wall index are
unchanged, so older readers can still access values, though they may
discard/leave stale auxiliary rows. A new open validates exact coverage
and repairs incomplete or missing order metadata using the previous wall
ordering (the only historical evidence available for legacy rows).
An unreadable/incomplete order falls back to legacy eviction; a capacity
admission without a confirmed victim returns its original value rather
than expanding the disk count.

Veil 75a8a6e9b0234e29360d3c730a5f318ae9676534 passed all 238 DHT library tests with rocksdb-cold,
including actual persisted order under all requested signed offset
magnitudes, same-second ties, overwrite, reopening, legacy cleanup and
overwrite, a 1025-entry migration crossing the batch limit, unchanged
age-index removal, failed admission and read-only atomic value/index
writes. CLI and embedded FFI rebuilt from this exact clean source;
unchanged hidden-volume/media hashes verified, and the four refreshed
artifact hashes recorded in the stand manifest. The native isolated
application-calendar text and ringing/cancel signaling test passed all
14 signed offsets in 72 seconds; both embedded devices shut down and
the three owned relay PIDs exited. No actual host clock change, production
deployment or release. Uncertain calendar ages after a different OS boot,
remaining signed lifetime policies and inactive causal presentation
settings are not solved by the capacity-order change.

### Restore the original cold DHT age on the same OS boot

RocksDB previously re-derived the local age of a persisted record from
the calendar date every time the application restarted. A forward jump
could discard a still-young cache entry; a rollback could reset its
estimated age. A cold write now records the age already assigned to the
entry, a sleep-inclusive uptime reading and a local boot digest. The
metadata is committed with the original value, sequence and first-seen
row. On a matching boot with non-regressing uptime, the restored age is
the recorded age plus the elapsed time since the write, without consulting
current calendar time. If boot continuity is absent, the old calendar
fallback remains, floored by the age saved at the write. This does not
estimate downtime after an OS reboot or correct an initial age inherited
from an inaccurate legacy calendar estimate. An age that cannot be
projected as a local Instant still falls back to the legacy backend path.

The original eight-byte calendar first-seen row stays readable on older
builds. The optional 44-byte extension is stored on the reverse row and
retired with its value; overwrites through the legacy API do not inherit
it. No new per-entry collection or larger RocksDB memory budget is needed.
Restore streams the first-seen rows into the existing map, without
materializing another vector of those rows or copying values merely to
check their existence. Volatile snapshots also now use the original
first-seen age of demoted entries, not the time when they moved into the
cold tier. Signed expiry, admission, capacity and origin policy are
unchanged.

Veil `a71eade073aa57884751462c9dedb5432064d069`: all 241 DHT library
tests passed with rocksdb-cold. The tests cover all 14 offset cases on
reopen, native uptime on macOS, the wall fallback and saved-age floor
without continuity, atomic read-only failure, legacy-row compatibility,
age across promotion, and the original age at volatile snapshot/restore
after a material delay before demotion.
CLI and embedded FFI were rebuilt from this exact clean source and checked
against the refreshed stand manifest before use. The isolated native text
and call-signaling stand passed at all 14 injected application-calendar
offsets in 67 seconds. Both embedded nodes shut down, and all three test
relay PIDs exited. The OS clock was not changed; there was no production
deployment or release.

### Count elapsed downtime when restoring a DHT value snapshot

Periodic and shutdown snapshots now capture a sleep-inclusive uptime
reading alongside the entry ages, with a local digest of the boot
identifier. The v2 file carries one optional observation for the entire
snapshot. On restore within the same OS boot, a matching non-regressing
reading adds the elapsed full seconds since capture. Entries that reach
the existing cache TTL are discarded before admission. Without continuity,
the saved age remains the estimate. Older v2 files use that same fallback.
The existing base64 JSON reader handles both file variants. Both writing
paths capture the snapshot on a blocking worker, and the optional clock
record adds constant storage without a per-entry allocation.

Veil `535f3760f58d8d096d6f43f54d0435e4769c66f6` passed 242 RocksDB-enabled DHT library tests and six
runtime persistence tests. Coverage includes the saved-age fallback,
same-boot TTL crossing, a real file written and reopened on macOS, wrong
schema rejection, and reading a v2 file without a clock record. The
existing native stand binaries still correspond to the earlier pin.

### Native linked-device settings and physical clock verification

On 2026-12-12 the native linked-device stand exposed two gaps. Two
devices of one identity share a logical author ID and sign with distinct
keys. Checkpoint receipts and compaction now distinguish the writers.
The v4 manifest binds the owner's preference grant to the physical
signing key. Full snapshots to an authorized device include the device
journal when its transport address differs from its logical identity.
The existing device roster and revocation checks determine the recipients.
No cache of per-message writer IDs was added. Compaction tracks one
latest legacy choice per writer and supported preference during the fold.

The native stand preserved both legacy locale choices through compaction,
moved the journal to v4, replayed a locale change made with the clock ten
years behind, and applied signed settings in both directions at all 14
offsets from ±2 minutes to ±10 years. The text and call-signaling stand
also passed all 14 offsets. Both used isolated relays built with Veil
`535f3760f58d8d096d6f43f54d0435e4769c66f6` and Hidden Volume
`580232baeac6d2c5cf6a7885f1ab8244bae87489`. Clocks were injected at the
application boundary. The call check covered ringing and cancellation.

Separate clock probes built from the current sources passed the 11-case
record/restart matrix on BlackView BV6600Pro, Windows 10, Windows 11 and
macOS.
The Android probe was removed after both phases. The Windows 11 workspace
and temporary files were on Y: and both Windows workspaces were removed.
The physical probes check the elapsed clock across a process restart.
The end-to-end preference tests ran on the macOS host. The v4 transition
remains enabled only by a debug test override.

### Group-call signaling with independently skewed application clocks

An authenticated group-call event outside the existing calendar window
now prompts a live check for that specific signed event. The reply is
bound to the group, channel, epochs, call, sender, recipient and nonce.
Only a current authorized peer can answer, and it must still hold the
published event within its local elapsed lifetime. Leaving or disposing
retires outstanding presence confirmations. Requests and replies use the
live transport and do not enter the durable outbox. A confirmed event
reaches the call service once. A later retransmission can then obtain
its lost outbox acknowledgement. The original signed calendar path and
current membership and channel rules still apply. The two new control
types do not change the encoding of ordinary messages for older clients.

The focused regression covers both directions at all 14 offsets, normal
delivery after calendar correction, duplicate suppression, an expired
reply and a late invitation from a room the author already left. The
native Veil stand verifies ringing, joining and departure both ways at
all 14 offsets. It uses isolated relays and the exact libraries recorded
above, with a stub media controller and injected application clocks.
This verifies signaling and group authorization. Credential validity and
actual group media under differing OS clocks remain separate checks.

### State ordering during an active group call

Group-call presence, departure and capture updates now carry a signed
publisher sequence. The ordinary signed calendar date remains available
for display, the existing freshness path and older clients. A companion
signature binds the publisher origin and sequence to the same event.
The receiver compares sequences within one publisher and requires a live
confirmation before adopting a replacement publisher for the same room
member. Recent retired origins are retained for the call-frame lifetime
in a bounded RAM index.

The focused regression held an older authenticated microphone and camera
update while the sender moved its calendar twenty years back. The newer
posture remained in effect when the old packet finally arrived. The test
then reopened the sender service, confirmed its new origin and refused a
packet from the retired process. It also checks that the original signed
bytes are identical for readers that omit the optional ordering proof.

The native Veil stand passed all 14 offsets and exercised jumps of twenty
years in both directions while a call was active. It verified microphone
state updates and departure in the same room. The application calendar
and elapsed clock are independent in this fixture. Media is represented
by a signaling stub. The native OS clock and certificate validity were
outside this run.

### Group media across separate processes

The two-process stand exposed a missing authorization path for group-call
controls signed by a linked device. The native session had authenticated the
device for a logical identity, but the receiver had yet to cache that person's
document in the group layer. It refused the freshness challenge, so the callee
never saw the invitation. When the group document is absent, verification now
requires the exact signing device to be known from authenticated traffic and
permitted by the native signed authorization floor. Both signatures and the
existing room authorization checks still apply. An explicit refusal from the
group document remains authoritative.

Two macOS processes joined one call while the callee's application calendar
was ten years ahead. The stand uses isolated relays and native media engines
with synthetic audio and moving video, without using the camera or microphone.
The receive counters, playout samples and decoded video advanced on both
ends at all 14 offsets. Both processes kept their original media engines.
The signed hangup stopped both receivers, reaching the remote side in about
26 seconds in the recorded run. An earlier cold-route probe saw no media
before its deadline. This covers live media through application clock
corrections, with native OS clocks and credential validity held constant.

### Group hangup over the realtime inbox

The delayed hangup was reproduced with separate endpoint traces. The receiver
had the signed end, but its first freshness challenge reached the other
endpoint about 22 seconds later, after the ten-second challenge had expired.
The sender raced the ordinary and realtime routes, but the realtime inbox
whitelist dropped the group-control kind. The realtime inbox now admits
authenticated group controls, checks the local block decision, and uses the
same group membership, epoch and signature verifier as the ordinary inbox.
Accepted lifecycle frame receipts use the bounded receipt queue.

The regression rejects an unproven sender, a blocked contact, a frame ID
from another namespace and a frame refused by the group verifier. An
authenticated member without a contact row reaches the verifier. A blocked
receipt send does not stop the next freshness control from being received.
On the separate-process macOS stand, the final build maintained audio and
video at all 14 offsets and both engines stopped on the signed hangup in
2.527 seconds, with the callee's application calendar ten years ahead.

### OVL1 identity proof bound to the session keys

The sovereign handshake used a five-minute deadline set by the sender
and an hour bucket derived from its calendar alongside the signed
delegation window. The two calendars could therefore reject a fresh
proof even while both peers considered the delegation valid.

Two supporting peers now negotiate a proof bound to the directional
hash of both fresh X25519 keys. The transcript confirmation authenticates
the capability negotiation. The master signature, device key signature,
identity bindings and the receiver's signed delegation date checks
continue to apply. A peer with the previous capability set uses the
legacy format and calendar checks.

The native duplex stand exercised all fourteen offsets with the same
two signed credentials. Devices authenticated and agreed on the session
keys through a one-day offset in either direction. At one and ten years
the earlier clock reported a future-dated delegation and the later clock
reported an expired delegation. Interval checks therefore still require
reliable calendar evidence at the receiver. The focused verifier tests
also cover the delegation boundary, both ephemeral keys, direction and
legacy proof handling. The system clocks were held constant while the
native handshake inputs were varied.

Veil `b5f6bc5d68d58d9cef00c58ab699efc1216ff356` passed 2,074
identity, protocol and session tests, followed by a rerun of the
expanded duplex matrix. The rebuilt embedded library exchanged
ordinary messages and call signals in both directions across all
14 application offsets with three isolated relays on the previous
Veil revision `535f3760f58d8d096d6f43f54d0435e4769c66f6`.
With the same rebuilt library and three rebuilt relays, native group
audio and video advanced at all 14 offsets and both engines stopped
on the signed hangup in 900 ms. All owned stand processes exited.

### Publication time evidence for delegation

Veil can obtain calendar evidence over a small TCP exchange before
establishing an OVL1 session. Each request carries the publication
network scope and a fresh random challenge. It requires two agreeing
signed replies from three independently operated witnesses whose keys
are configured in advance. The agreement assumes at most one faulty
witness. The conservative interval includes the witnesses' declared
error and bounds the round-trip time with the suspend-inclusive clock.
The query accepts replies for eight seconds and the verified interval
expires after thirty seconds.

The verified interval can drive native delegation renewal and
document verification. The lower bound sets the issuance date and
caps the renewed lifetime. The upper bound protects expiry. Renewal
checks the prior signed document and refuses to move its issuance
backwards. The new signed document must verify over the current
interval before it reaches disk.

An isolated TCP stand renewed an expired device and verified the new
document with one witness ten years ahead. It also checked both
ten-year local calendar offsets, a stale renewal with unchanged
on-disk material and a verification interval crossing expiry. The
focused tests cover nonce and network binding, duplicate or
conflicting replies, missing agreement and elapsed-time expiry.
Veil `b76d881098a6f37ef908c97ac648a2c88a950554` passed 474 identity tests
and compiled through the CLI and embedded FFI. The native API requires
explicit witnesses. The installed xVeil application and seed
configuration continue to use their existing clock sources.

### Witness time in xVeil recovery

The staged renewal used by the recovery screen, the trusted-device
flow and opportunistic renewal can call the witness-time FFI in a
worker isolate. It rechecks the lifetime of the identity and the
selected source after the worker returns, before committing the new
document to storage. A failed witness quorum leaves the previous
document in place. The build option applies to an ordinary identity
whose live node and current settings both permit direct routing.

The optional build-time define `XVEIL_PUBLICATION_TIME` holds JSON
with a hex-encoded 32-byte `scope` and a list of three `witnesses`.
Each entry holds a literal socket `address` and a hex-encoded 32-byte
`public_key`. The scope identifies the configured time service.
Deployments supply their own independent witnesses and pins. The
default build continues to use local clock checks and offline renewal.

On macOS, the real recovery UI reopened a trusted profile, fetched
signed responses from three loopback endpoints, and saved and applied
the renewed certificate without prompting for the secret. The UI
calendar guard was deliberately offset by ten years. One endpoint
reported an outlying date. In a separate run, three correctly signed
but disagreeing responses left the prior certificate intact. The
native OS clock was held constant.
Veil `db046093dc86f390dc83e4bd74b14b0db454da4c` includes the revised
ABI contract and a native check that malformed configuration clears
the secret. At that stage, peer admission still used the local system
clock.

### Witness time in OVL1 admission

Veil accepts the same scope and three pinned witnesses in the optional
`[publication_time]` table with three `[[publication_time.witnesses]]`
entries. xVeil passes its build-time `XVEIL_PUBLICATION_TIME` pins through
on identity boot when direct witness connections are allowed. The
deferred node applies them with the rest of the live configuration.

For peers exchanging sovereign proofs, the verified lower endpoint
is used for activation and the upper endpoint for expiry. A node
that configured the witnesses refuses the proof when a fresh quorum
is unavailable. It rechecks the proof on each newly admitted connection
instead of letting a resumption ticket carry a previous decision.
Concurrent handshakes share one in-memory sample and one refresh.
Direct witness connections require a profile that permits them.

The duplex OVL1 test admits real signed delegations across all fourteen
injected calendar offsets with one witness reporting a ten-year error.
It refuses an otherwise valid delegation when the verified interval
straddles its expiry and refuses admission when all three reports
disagree. A live TCP listener test applies the source through runtime
configuration and exercises the resulting admission without changing
the host's system clock.

At this stage, the source covered peer delegation checks inside OVL1.
The witness endpoints and keys used here are local test fixtures.

### Witness time in standalone issuance

When witnesses are configured, cold start and deferred promotion use the
verified lower bound to issue a standalone Ed25519 delegation. The signed
document must verify across the full interval before publication on disk.
The promotion checks quorum before persisting the applied configuration or
stopping the current node. On unchanged configuration the node retains the
existing signed document.

The standalone maintenance task uses the shared witness source to renew
the delegation. It schedules refreshes over suspend-inclusive elapsed time
and rechecks the verified interval before replacing the document. Temporary
witness outages leave the existing document available. Increasing validity
still requires the signed issuance order to advance.

Native runtime tests cover first issuance and renewal with the witness
calendar ten years ahead of and behind the host. A deferred boot test
preserves the original config, identity and running tasks during a failed
quorum, then promotes successfully when matching signatures are supplied.

The same stand reproduced a separate ML-KEM publication failure. With
the host ten years ahead, the newly issued standalone document was valid
at witness time, and the ML-KEM publisher tried to start its certificate
at the host's calendar date, past the delegation's expiry.

Hybrid identity creation in xVeil and signed inputs outside standalone
delegation still require separate calendar handling. Previously signed
documents dated far into the future need a recovery path that preserves
rollback protection.

### Witness time in delegated key publication

Cold start, identity reload and periodic publication use the same path
for the ML-KEM certificate and relay X25519 record. A configured witness
quorum supplies the start date. The signing delegation must cover the
entire verified interval, and its expiry bounds both records. The
publisher snapshots the ML-KEM and ratchet public keys from one rotation
generation. The periodic publisher retries unavailable witness time with
a bounded backoff. Witnessed standalone renewal requests an immediate
republish of both records.

The local DHT stand now obtains both records at cold start and after
automatic renewal with the witness calendar ten years ahead of and
behind the host. Both signatures verify at witness time using the new
document and match the runtime's public keys. Three signed, disagreeing
reports leave the identity document available and produce no delegated
key records.

The consumer checks of remote records and calendar-based epoch selection
for derived mailbox keys remain separate from this publication fix. The
same fixture demonstrates the consumer dependency by passing the wrong
local wall time to the existing verifiers.

### Witness time in certificate resolution and mailbox authentication

The IPC, proxy and mailbox resolvers share the node's configured witness
source. Async lookups can refresh the sample, and synchronous cache reads
require an existing sample that remains fresh across suspend. The resolver
checks the complete interval against the signed document, certificate and
delegation windows. Cache entries retain their effective activation and
expiry. The shared authorization floor still fences a newer revocation
before a certificate is returned, and a cold persistent store with no
witness sample preserves its bounded records for verification on use.

Offline mail uses the verified calendar for the sender document, signed
envelope date and freshness check. Sealing dates the envelope from the
same clock used to resolve the recipient's certificate. A missing quorum
returns a retryable mailbox outcome.

On the local runtime stand, key publication, resolution, a cached
per-device read and an authenticated mailbox round trip use a calendar
ten years ahead of and behind the host. A warm-cache test exercises both
boundaries by extending the witness interval outside the signed window.
A valid local certificate is refused by both the synchronous and
asynchronous lookups when the configured witnesses disagree.

The calendar for derived ML-KEM key epochs and retired seed retention
still needs to be corrected independently. Live frame authentication
and other callers of the synchronous device proof policy have separate
clock inputs.

### Witness time for outbound application ratchets

IPC sends use the node's calendar evidence when choosing a previously
verified device and when admitting a recipient certificate to the
ratchet. The final check follows any wait for the host's durable send
floor and checks both effective certificate boundaries before consuming
a chain step. Reliable sends can refresh expired evidence on demand.
The time shared by local bookkeeping and encrypted send stamps is still
the local date. An unavailable configured quorum cannot authorize the
ratcheted send. The relay compatibility path also reads signed fallback
keys through the verified resolver.

The IPC integration regression exercises direct and relayed sends with
witness calendars ten years on either side of the host. A recipient can
open and authenticate those frames. Missing evidence, a window that has
not started and a window that has ended are refused without writing a
frame or advancing the existing chain.

This test chooses the witness calendar at the resolver boundary. It
does not exercise two machines with different receive clocks. The
receive-side decision still has independent wall-clock inputs for
certificate revalidation, prologue freshness and capability negotiation.
Relay transit expiry and local key-rotation epochs also have separate
calendar dependencies.

### Witness time for inbound application ratchets and device authorization

Direct and relayed ratchet opens, delegated session ingress and the host
device-proof check use the configured witness interval for authorization.
The receive cache keeps both effective certificate boundaries, and a
persisted ratchet deadline cannot authorize a device by itself. Each
key needs one additional 64-bit date. Eviction at the existing limit
takes place before inserting, so a full device directory keeps its
existing allocation. Local
conversation timestamps and the existing retained-secret lookup retain
their separate clock input.

When an input requires a fresh sample, the dispatcher starts a shared
background refresh. Active traffic can refresh the sample before its
deadline. The dispatcher defers a ratcheted envelope without using its
content ID or advancing its receive chain when there is no usable sample.
Tests retry the same ciphertext after the refresh and check Signed
provenance for both a first frame and a held conversation. They also
exercise the two certificate boundaries with a held conversation.

The loopback stand uses three TCP witnesses with signed reports and both
directions of the 2-minute, 1-hour, 1-day, 1-year and 10-year offsets.
The sender and relay in this fixture still use the host's calendar for
envelope transit. A direct frame arriving after inactivity may require a
sender retry while the witnesses are queried. Relay transit expiry,
ratchet restart ordering and capability stamps, and the calendar for
mailbox key rotation still need independent handling.

### Relay envelope lifetime and local delivery deadlines

The legacy Forward wire timestamp is now stamped from the verified
calendar when witnesses are configured. This covers ordinary IPC and
family sends, directly addressed encrypted chunks, media fallback and
the proxy frame wrapper. The receiver and intermediate relay check the
envelope window against the same kind of verified interval before
decoding payload bytes or reserving dedup state. A calendar mismatch
drops the frame without a protocol strike. An overflowing lifetime
remains malformed.

The terminal passes the remaining wire lifetime to reassembly as a
local elapsed budget. Reassembly, replay-record cleanup and acknowledged
retry deadlines use a monotonic clock. A later system-date correction
cannot advance or extend an already admitted retry or partial transfer.

The IPC integration regression checks that outgoing relay envelopes
carry the witness date with ten years of offset in either direction.
The loopback relay test exercises both directions of every offset in the
matrix. Expired and future envelopes leave the same content ID eligible
for the valid envelope, which crosses an intermediate relay and opens
with Signed provenance at the destination.

The wire format is unchanged in this iteration. A legacy relay or node
without configured witnesses still validates absolute timestamps with
its local clock. A relative lifetime carried across hops, the timestamp
of signed ratchet feedback, and key-rotation epochs remain separate work.

### Relative lifetime across ordered relay sessions

Ordered Forward records now carry an optional remaining lifetime in
milliseconds, bounded by the original TTL. Each updated hop converts it
to a local monotonic deadline. The source and relays deduct elapsed time
before handing the record to the transport. This includes route discovery
and waiting in the canonical session or an ordered child stream. A zero
budget is discarded before creating a deduplication entry. Chunks and
retries keep their existing local deadline across queue admission.

The original fields stay on the wire for older readers. A legacy relay
can apply its existing calendar validation and may strip the extension
when forwarding. QUIC realtime datagrams retain their existing framing
and calendar validation. The relative value controls local scheduling.
It supplies no certificate time, identity proof or durable mailbox
expiry. The receiver cannot measure time spent in transit before ingress
from this field alone.

The native relay fixture sends a signed application message through two
updated relays with the legacy calendar field set ahead and behind by
2 minutes, 1 hour, 1 day, 1 year and 10 years. It first presents the same
envelope with a zero budget, then verifies delivery with a positive
budget and Signed provenance. Separate fixtures verify expiry after
queueing, legacy field preservation and unchanged realtime datagrams.

### Signed ratchet repair and live authenticated delivery

The relayed ratchet recovery response now uses the same calendar sample
for its signed timestamp and its compatibility Forward header. The
live authenticated onion senders use the configured publication-time
source for signing. The receiver uses its own verified interval to
resolve the exact sender document, check the signed freshness window
and signing subkey, and enforce the durable device authorization floor.
It reads the interval again after resolution, before applying repair
or delivering to an application. The signed wire fields and the five-minute freshness check
are unchanged. When a witness quorum is configured, a missing sample
does not authorize the message using the system clock. With no source
configured, the existing system-clock policy applies.

The live replay cache now measures its retention monotonically. Its
record capacity stays bounded and the default retention covers the
entire accepted window, including nonce entries first seen at the
future edge. The local expiry of onion reply routes also uses elapsed
time, including suspend on supported platforms. The application owner
check and retries within the existing reply lifetime still apply.

The native runtime fixture uses a real signing key and a separate
sender document. For each of the five clock offsets in both directions,
two signed TCP witnesses agree and a third reports the host date.
The receive path applies a current repair response once, rejects a
correctly signed stale response, and rejects a repeat of the current
one. This exercises the live verifier on a local runtime. It does not
change the host calendar or test mobile or desktop application binaries.

### ML-KEM key rotation and offline mail across a restart

Startup, identity promotion, and the periodic ML-KEM rotation use
publication time from the configured witness quorum. When the quorum
is temporarily unavailable, a node with a previously provisioned
identity can still start. Its provisional epoch is ineligible for a
certificate until the rotation task establishes the epoch. Existing
persisted ML-KEM keys retain their configured behavior. A disabled or
unsupported short rotation interval uses epoch zero for derived keys.

For derived keys, startup re-derives the immediately preceding epoch
from the same identity and retains it for the remaining overlap of the
selected epoch. Retired seeds are aged using elapsed time, including
suspend on supported platforms. Mailbox decapsulation and ratchet
first contact read the same seed ring. Each ratchet DH secret is
derived from the exact decapsulation seed of that candidate, avoiding
a mixed pair across a concurrent rotation. The cap on retired seeds
is unchanged.

A local runtime test seals mail just before an epoch boundary, stops
the node, then starts it with quorum reports from just after the
boundary and opens the original blob with the restored seed. Both
directions of a ten-year host-calendar mismatch are exercised.
Without configured witnesses, cold-start epoch selection still uses
the local calendar. While running, the fallback epoch advances from
that starting date by elapsed time. The restart recovery reconstructs
one predecessor, so it cannot infer a key chosen by a legacy build
from an arbitrarily different date.

### Relative lifetime on negotiated realtime Forward traffic

The realtime Forward extension carries a bounded remaining lifetime in
milliseconds. Only the strict loss-tolerant form can use it. It adds
no relay priority or source role. Every updated hop subtracts its own
wait before sending. A locally refused frame that qualifies for one
alternate ingress retains the earlier of the two deadlines.

The session advertises support for the extension independently of
the neutral transport hint. Before encryption, a session to a legacy
peer sends the original frame layout, including the original calendar
fields. This also covers a fallback to the ordered carrier. An updated
relay can continue carrying a relative budget once it has accepted a
legacy frame using the legacy time check. A path through an old peer
can therefore still depend on that peer's calendar. Like the ordered
extension, this field measures local work and queue residence, with
no estimate for time in transit between hops.

The loopback harness forwards through two real QUIC relays, with the
legacy timestamps offset in both directions by 2 minutes, 1 hour,
1 day, 1 year and 10 years. It checks the received extension across
the source and relay links and exercises both ordinary operation and
rekey. The same test with legacy ordered carriers checks the original
wire layout and unchanged neutral scheduling.

### Persisting the local mailbox epoch without witnesses

The witnessless rotation uses an authenticated per-device epoch
checkpoint. The first migration uses the legacy calendar epoch to
preserve the existing derived key. Once that checkpoint is saved,
later starts use the saved epoch. A matching boot marker carries
elapsed time across app restarts, including system sleep. After an
OS reboot the process resumes with the credited elapsed time in the
checkpoint. It does not infer unavailable downtime from a wall date.
Periodic progress checkpoints bound the amount of uncredited running
time lost across a reboot. In xVeil the periodic interval is twelve
hours to limit padded vault commits.

For xVeil, the working identity directory is temporary. The host
loads this device's checkpoint from its open identity storage, and
acknowledges a proposed checkpoint only after the storage write
completes. Veil publishes a newly selected epoch only after that
acknowledgment is readable in its private directory. The checkpoint
carries no decapsulation seed and a different device's or altered
record fails native authentication. An unreadable protected record
leaves the epoch pending.

The native tests cover ±2 minutes, ±1 hour, ±1 day, ±1 year and
±10 years on reopening, same-boot and reboot elapsed credit, the
host acknowledgment boundary, and mail opened by a restarted node.
The host test delays its storage write, verifies the acknowledgment
gate, and restores the checkpoint under a new runtime lease. A
first start with no checkpoint or trusted time still uses the
existing calendar migration rule, and certificate expiry remains
an absolute-time check.

### Keep witnessed time through a short outage

The node still attempts to refresh a publication-time quorum on its
30-second cadence. If the endpoints stop responding, for up to ten
minutes from the last successful quorum it projects the original
interval with the OS sleep-inclusive clock. During this window it widens
both bounds by a whole-second rounding of a 1,000 ppm drift allowance.
The full interval must fit within the certificate lifetime. An interval
crossing expiry remains a rejection. A missing quorum cannot create a
sample or renew its age, and the system date cannot supply a fallback
for a configured witness source.

A configuration reload preserves the sample only when the configured
scope, witness addresses and witness keys match. A new process still
needs its first authenticated quorum. The default configuration without
explicit witness pins does not gain an authenticated calendar from this
change.

Six publication-time tests passed on Windows 10 (19045) and Windows 11
(26300). They include two agreeing loopback signers and one ten-year
outlier, loss of all three endpoints, projection after 30 seconds, and
the cold client refusing to establish time without a quorum. The actual
Windows elapsed clock and TCP stack were used. The system dates were
left in place. The Windows 11 probe ran on Y:, and both probe processes
and their scratch directories were checked after cleanup. The macOS
live-listener test authenticated a peer after reapplying the node
configuration with the original witnesses offline. The Android arm64
probe cross-compiled. A handset run remains pending.

### Linux publication-time witness service

Veil CLI runs a foreground witness with a separate owner-only Ed25519
key. The Linux service reads the kernel's synchronization status and
maximum UTC error for every request. It signs only when the kernel
reports normal synchronization and the rounded error is within the
protocol limit. A clock alarm, absent synchronization or excessive
uncertainty leaves the request unsigned. Requests are bound to the
configured publication scope and accepted with bounded concurrency.

On a Linux arm64 VM, the rebuilt CLI generated three keys, started
three listeners and verified a fresh signed interval using their pins.
`check-quorum` accepted two available witnesses and rejected one
remaining witness and a different publication scope. The three test
processes and their temporary key directory were removed. The test
instances shared a VM clock. The service tests also simulate one
witness losing synchronization and a third reporting a ten-year
outlier. A deployment still needs distinct operators and UTC sources.

### Show the live certificate verdict in xVeil

For an identity configured with witnesses, xVeil checks the signed device
document against the publication-time interval used by its running Veil
node. The admin call returns the shared, projected interval and schedules
a refresh when needed. Pending evidence and intervals crossing a validity
boundary have a separate status in xVeil. The recovery dialog waits for
confirmed expiry. Profiles without configured witnesses keep their local
calendar path.

The macOS Flutter test queried the rebuilt embedded node through the
public FFI and received signed time about 35 seconds ahead of the host
clock while the third witness reported a ten-year outlier. The Dart
tests exercised both directions of the skew matrix and a login transition
from pending evidence to confirmed expiry.

### Restore a witnessed sample after restarting xVeil

Veil writes the original witnessed interval and its monotonic observation
into a sealed local checkpoint. The seal binds the record to the device
key, publication scope, pinned witnesses and OS boot. Reopening it keeps
the original ten-minute deadline and drift allowance. A changed endpoint
configuration, a corrupted record, an OS reboot or missing boot evidence
requires a fresh quorum when there is no usable in-memory sample.

xVeil copies the newest checkpoint from its temporary node directory to
the active profile on graceful teardown. It restores that record before
promoting the next embedded node. This adds at most one profile write per
teardown. If the process is killed before saving the record, the next
launch can use only a checkpoint already in the profile.

On macOS, the rebuilt embedded node verified the interval with three
loopback witnesses. The test stopped the node, reopened the profile
through the test storage adapter and launched a new native node in a new
lease after closing all witness sockets. It recovered usable time through
the public FFI. Windows 10 and 11 passed the sealed-file round trip using
their real boot clocks, along with checks for an expired record, a changed
boot or signing key and corrupted bytes. The Windows 11 probe used Y:.

### Share Android boot evidence with embedded Veil

During app startup, Android's boot-count and non-backed-up installation
nonce can provide the same local-only boot digest to Dart and Veil.
Veil prefers the kernel boot UUID when it is readable. Its embedded FFI
accepts a nonzero application digest once per process and permits an
identical retry. Elapsed time still comes from the native sleep-inclusive
clock. The digest stays in the process and in locally keyed checkpoints.

An isolated APK on Blackview BV6600Pro (Android 11) read the production
Kotlin boot evidence and called the rebuilt FFI before and after a full
process restart. Both runs reported the same boot and increasing uptime.
The FFI refused a zero digest and a conflicting replacement. Two native
tests also passed on the phone, including sealed checkpoint restoration
using the real Android boot clock. The kernel UUID was readable on this
phone, so the device run does not cover a sandbox with that access blocked.
The isolated app and the native test process were removed after the run.

### Restore witnessed time from an encrypted Android profile

An isolated xVeil build on Blackview BV6600Pro (Android 11) created a
hybrid identity in a fresh Hidden Volume profile and fetched an interval
from three pinned Veil witnesses through private ADB forwards. The test
entrypoint passed the interval from the embedded node to the app's
certificate health check. The certificate remained current when the Dart
calendar input was offset by ten years in either direction. The test kept
the Android system clock in place.

The app stopped the native node gracefully and found the sealed time
record in the encrypted profile. With all three witnesses stopped and
the forwards removed, a new Android process reopened the same profile
and recovered the interval through the embedded node. Both calendar
offsets passed again. The isolated package and its processes were removed.

The first attempt exposed an isolate boundary error on first-run phrase
derivation. The worker closure captured the open profile's asynchronous
storage state. The fix constructs the isolate callback in a top-level
function that receives only the phrase. The full Android run used that
fix. Twelve macOS identity-origin and restored-device-key tests passed,
including first-run provisioning through the worker with open storage.

That Android run checked an already issued certificate.

### Issue the first device delegation using publication time

For builds with pinned publication witnesses, xVeil uses their signed
interval for a newly created hybrid identity, for recovery-certificate
import, and for classic recovery from a phrase. The native worker uses
the lower bound for issuance and the lifetime cap. It verifies the new
document over the current interval before writing it. A missing quorum
leaves the device document unwritten, so a retry can use the same local
device key and recovery credential. Anonymous profiles and builds without
pins keep their existing local issuance path.

On macOS, live worker-isolate tests used an agreeing witness pair ten
years ahead for hybrid and classic provisioning and ten years behind for
recovery-certificate import. The third witness reported an outlying date.
Each test first refused three disagreeing witnesses and then successfully
retried, verifying the new validity window. Import also verified the
original identity address. 104 Veil sovereign-flow tests passed.
The 19-test Flutter run also passed, covering those three cases together
with the existing renewal, checkpoint and local provisioning tests.

This changes first issuance. Device linking, delegation merges and
revocation use separate signing paths. At this stage the new issuance
entry point had only been exercised on macOS.

### Verify delegated device updates against publication time

With configured witnesses, the link source certifies the joining key
against the verified interval. The receiving device verifies an incoming
document before adopting or merging it. Revocation verifies the signed
result before persisting it. A mutation preserves the signed document
revision when the lower bound of a later quorum is slightly earlier.
Combining documents retains the latest signed revision and existing
tombstones. The legacy entry points retain their local-calendar behavior.

xVeil executes the witness queries off the UI isolate. A witness outage
leaves the stored document untouched. The background applier rolls back
its admission watermark and rereads the authenticated journal after an
elapsed delay when publication time is unavailable. The retry retains no
document body of its own.

On macOS, the native Flutter stand exercised both ten-year offsets and
checked hybrid issuance, delegation, named adoption, merging, and
revocation. Three disagreeing witnesses left both profiles unchanged.
The related Flutter suite passed 84 tests and the native sovereign-flow
suite passed 104 tests. On Blackview BV6600Pro
(Android 11), an isolated arm64 xVeil build used real Hidden Volume
profiles, embedded Veil, and separate pinned loopback witness sets for
the two offsets. Both runs passed first issuance, delegation, named
adoption and revocation. Test keys used reduced routing proof-of-work
to isolate the certificate operations. The handset's system clock stayed
in place, and the test package, witness process and ADB forwards were
removed afterwards.

The QR pairing deadline and the surrounding device-journal announcement
still have calendar checks outside the signed identity document. These
checks need their own two-device skew cases before the full ceremony can
be considered independent of device clocks.

The legacy FFI authorship check `veil_identity_document_authorizes`
also still reads the host calendar. It refused a valid merged document
in both skew directions when called from the stand. The witnessed merge
itself succeeded and retained the appropriate key. Group authorship
and device evidence callers that reach that FFI need a clock-independent
verification path that preserves the distinction between historical
authorship and authorization for new actions.

### Verify delegated group authorship with authenticated time

An xVeil build with pinned witnesses now uses the embedded Veil node's
verified interval when checking delegated signatures. Historical checks
require a key listed in the signed document and a current document signer.
Live control, call and content-request checks also require the acting
device's own delegation to cover the interval. Receive-time checks use the
verified interval even if the host timestamp is before the Unix epoch.
The original author timestamps remain in signed rows for display and the
application's ordering logic.

The embedded node can supply conservative bounds across a short horizon.
xVeil charges time from before the local query using continuous uptime.
The bound cannot extend the native witness sample or survive a host
clock regression. The signature cache retains the signed validity bounds
and rechecks the current interval on every hit without recomputing the
signatures. Locally stored master-signed tombstones remain authoritative
for denying a revoked device even after the document's own expiry.

The macOS Flutter stand signed messages, control entries and call signals
with the sender clock ten years on one side of witness time and the
receiver clock ten years on the other. It exercised both directions.
Pending evidence and expiry crossing refused delegated operations,
and a signed revocation invalidated the same cached writer. A separate
live embedded-node test obtained a bounded window through the production
FFI. The core tests checked its deadline across the transition into
holdover and the Flutter tests charged suspend and slow local queries
to that deadline. The related Flutter regression run passed 630 tests,
and the native publication-time and identity FFI suites passed 22 tests.

An isolated arm64 xVeil build on Blackview BV6600Pro exercised both
offsets with real Hidden Volume profiles and a running embedded node.
A verifier under a different identity obtained its interval from the
native node and accepted the delegated message, live control and call
signatures. Revoking the signing key rejected the previous signatures
through the same verifier. The system date stayed in place. The stand
package, its processes, the loopback witnesses and ADB forwards were
removed after the run.

This verifies the signature path. Full delivery and device-link ceremonies
with two independently skewed devices still need a stand run. In
particular, the pairing flow and device-journal projection still have
checks outside the delegation verifier.

### Measure live QR pairing on the issuing device

An issuing device opens a ten-minute QR using elapsed time, including
device sleep where the OS provides a continuous counter. A joining
device scanning a v2 QR asks that live issuer for approval. The
encrypted response authenticates the nonce from the joining device's
current request. A reply saved from another connection cannot approve
a new request. The source checks the same deadline before answering
each request and the joining device still checks the identity and the
physical device named in the QR.

After authenticated approval, the target stores the existing group and
manifest binding with a seven-day admission deadline. A process or node
restart during the same OS boot uses boot time. Across a reboot, a
pinned witness interval can establish that the deadline has not passed
if the accepting device recorded witness time when approving the grant.
If the receiver cannot establish a remaining interval, it waits for
usable witness evidence or a new approval. The compatibility timestamp
is retained for v1 devices and the manually copied legacy token.

The unit stand uses opposing ten-year offsets in both directions. It
exercises a real encrypted LAN exchange, mismatched recipient and token,
application restart, OS boot change, the witness deadline, and a QR at
its expiry boundary. A second socket test returns a previously recorded
authentic encrypted response and checks that the new request rejects it.

The macOS UI stand uses the actual QR, a native relay island, and real
Hidden Volume containers. With one application's clock ten years behind
and the other's ten years ahead, the joining device restarted under the
source identity, retained its physical key, acquired the device roster
and existing chat history, mirrored incoming and outgoing messages, and
recovered a later message after another restart with its external chat
peer offline. The host clock stayed in place. The reverse offset
direction was exercised by the LAN and admission tests, and is still
needed for the full native delivery matrix.

### Order device document updates by the signing device's journal position

Live document application and startup replay read the same validated device
journal. A document update can use its signed row position when the event
names the physical key that signed that row. The original timestamp and
wire payload stay available to older clients. JSON fields cannot supply the
local ordering proof. Compaction keeps the admitted document winner alongside
the calendar-based routing projection and retains the predecessors needed by
an older chained writer.

The regression reverses the issuing device's clock between two document
updates, replays the superseded one, and compacts under a third date. It also
checks a future row naming a different physical key. On the macOS UI stand,
the fast linked device sent a signed document update to the slower device
with the application clocks twenty years apart. The receiving journal exposed
the verified position immediately. The same run exercised linking, history,
message delivery and reconnect after a restart. The legacy owner-routing
marker and manually copied pairing token still have calendar checks.

The first native run passed the functional assertions and timed out during
stand teardown. Its remaining relay processes were stopped. A run with
diagnostic logging then passed all assertions and completed teardown.

### Resolve the owner device from its signed journal announcement

An owner announcement with a verified signing-device position can select the
physical route even when its timestamp is in the receiving device's future.
It must be signed under the sovereign owner identity, name the signing key,
and come from a key that has never been admitted as a linked member of this
group. The already supported owner device in a signed manifest takes precedence.
Current tombstones are checked before fan-out commits to the selected address.
Competing eligible physical keys fall back to the logical identity address.
Older announcements that lack a verifiable physical association still use
the compatibility lookup.

On the macOS UI stand the owner's application clock was ten years ahead and
the new device's clock ten years behind. After QR linking and a restart, the
linked device selected the physical owner address and delivered a journal
update back to it. The tests also cover owner impersonation by a linked key,
the same claim after the key is removed, conflicting potential routes, and
fallback after a tombstone. System clocks were kept unchanged in that stand.

### Confirm manually copied device codes through Veil

A current joining device advertises support for the v2 offer. The code
names the issuing and receiving device keys. After pasting or scanning
it, the receiver sends a fresh challenge over Veil rendezvous and asks
for a one-time return route. Each endpoint verifies the other device's
signature. The issuer signs a grant only within its 30-minute elapsed
window. The grant applies to the exact code, target and current request.
A recorded response cannot authorize a different request. The source
keeps the setup sheet open to answer and the receiver saves the usual
boot-relative admission only after verification. Legacy codes retain
their compatibility expiry rule.

Two native macOS manual-link runs used opposing ten-year application
offsets. Both exchanged the proof over relays and reached group adoption
after restarting the target. The two directions exercised respectively
history and messaging after reconnect, and journal delivery back to
the physical owner. A LAN QR run under the same skew passed as well.
The first ordinary relay send was admitted by the native carrier but
did not reach the live pairing inbox, so the verified path uses the
published rendezvous directly. The native test matrix passed all three
cases and its processes exited. The six-file Flutter regression
selection passed 660 tests with 48 skips. System clocks were unchanged.

### Carry witness configuration into distribution builds

The builder passes the deployment's public witness configuration to
Android, Windows, Linux, macOS and iOS via `XVEIL_PUBLICATION_TIME`.
The GitHub release workflow reads the same repository variable; an
ad-hoc macOS build also accepts it from the environment. The build plan
checks the scope and the three distinct addresses and public keys. Tests
verify the configuration reaches the Flutter compiler as one argument.
This does not provision witnesses. Real production endpoints and pins,
and full acceptance across independently skewed device clocks, still
need verification before release.

### Cold boot with independent native calendar offsets

The macOS process stand starts each device in its own Flutter worker.
A test-only Darwin library offsets the realtime clock reads of that
worker and its embedded Veil library. Each worker records the local
calendar it saw, evidence that Veil read the offset clock, and the
verified interval it fetched from three loopback witness services.
The host, the relay island and the witnesses use their normal clocks.
The elapsed clock is also unchanged. Kernel file timestamps and
physical device clocks are outside this fixture.

With opposite offsets of 2, 5 and 30 minutes, 1 hour, 1 day, 1 year
and 10 years, separate identities established contact, delivered and
acknowledged one message in each direction, rang audio and video calls,
and transferred a file with matching bytes. An eighth case linked a
device at minus ten years to an owner at plus ten years. Both received
the same message; an outbound message from the linked writer appeared
on the owner; after restarting, the linked device recovered a later
message even with the external chat peer offline. The debug pairing
hook now uses the same witness configuration as the ordinary UI when
delegating or adopting a device document. The in-call media plane was
outside these checks.

To repeat the eight cases, use the normal native process stand
environment and point `XVEIL_E2E_WITNESS_DEFINES` at a Flutter defines
JSON file. Its `XVEIL_PUBLICATION_TIME` value is a JSON string containing
the scope and the three private stand witness addresses and public
keys. Run `TMPDIR=/private/tmp/ flutter test --no-pub
test/e2e/native_wall_clock_process_e2e_test.dart`. The test compiles
its interposer in an owned temporary directory.

The repository used by the release workflow has no
`XVEIL_PUBLICATION_TIME` variable. The stand's loopback services were
removed and cannot supply production builds. Release checks also
confirmed that Hidden Volume v2.8.0's remote tag points to the exact
pinned revision `580232b` and that all twelve published binaries match
their released checksum manifest. The pinned Veil tree differs from
published v0.11.63. No tag or production seed configuration changed.

### Recover delivered status after a device restart

The device journal gives a valid terminal delivery receipt precedence over
retry progress or failure for the same message. A receipt can take effect
with either calendar offset. It survives the journal's date-based eviction
within the existing shared cap on per-message rows. The outgoing message
keeps its original displayed date. A regression compacts and reads back
receipts stamped ten years behind and ten years ahead while the journal also
holds a retry failure for each message.

### Replicate call history and read positions across clock differences

A verified call result can apply as soon as its device journal commits it.
The existing outcome and duration comparison still reconciles the results
for one call, and the original start date remains visible. Device-log
compaction keeps valid call results within the existing count limit even
when the sender's date is older than its age window.

The Veil stand publishes call history in both directions with opposite
application-clock offsets from two minutes to ten years. It checks that
the other device sees the original date and duration, that the final
result replaces a later-dated provisional entry, and that two results
published while the sibling was offline reach it after compaction and
restart. The committed-batch test checks that a blocked or failed write
remains invisible.

Signed direct and group read positions now take effect by sequence across
the same clock boundary. Another stand reads from the device ten years
ahead, verifies the sibling clears the same message, then sends a new
message and verifies both devices still show it as unread. The stand
reverses the clocks, reads from the other device and verifies the state
after restart. Earlier calendar-only read markers keep their legacy rules.

### Retain newly recorded calls when history is full

The storage transaction that records a new local call also allocates its
logical order and writes the publication obligation. Linked devices keep
the order in the signed call result. The visible call journal and the
bounded device journal select calls by this order, with stable call IDs
breaking ties. The screen still displays the original start date.
Entries created by older clients use their dates as the legacy fallback.

On the Veil stand both encrypted journals start at the 200-call limit.
New calls keep their order and original dates on both devices across all
opposing offsets, including ten years. Storage tests check that a corrected
entry cannot move the durable counter backwards across restart. Device-log
tests cover the separate 250-result compaction limit.

### Replay individual message edits and deletions after a cold start

The device journal applies signed, conversation-scoped deletions and edits
with an explicit revision independent of the sender's date. Compaction keeps
admitted edits by local journal append order within the existing per-edit
count limit. On replay, deletions take effect before any stored message body
can be restored. Legacy edits without a revision keep the earlier date rule.

The native Veil and Hidden Volume stand imports a sibling snapshot while the
receiver is offline. The receiver starts ten years behind with both source
devices offline. It restores edits made with the sender ten years ahead and
ten years behind, preserves a deletion, and leaves an untouched message in
place.

### Clear the observed conversation on linked devices

A local clear records a durable cut of the local store and queues the ids of
the erased messages for the signed device journal. Linked devices receive
bounded chunks keyed by conversation and exact ids. This lets separate clears
accumulate across clock changes and prevents a clear from suppressing a new
post just because its date or sequence looks older. A late copy of a named
post is suppressed by the same durable tombstone as an ordinary deletion.
Held messages are discarded by id as well.

The native stand refuses the first journal publication, restarts the sender
with its clock ten years ahead, and commits the queued erasures. It imports the
signed snapshot with the receiver offline and starts that device ten years
behind while the sender and chat peer are offline. A named post is removed,
an unseen copy cannot be replayed, and a different id with a lower sequence
and an earlier date is preserved. The same id in another conversation is
also preserved. A storage test interrupts the local clear and checks that
recovery does not sweep a post appended after its original cut.

The older linked-device clear format is still readable. Both linked devices
need to understand the new batches to apply new clears. Clear requests sent
to a separate identity still use the existing bounded watermark wire format.

### Bound consent to a direct clear at receipt

With the default ask policy, a new direct clear request records the next
local message log position. Repeated delivery of the same pending request
keeps the original position. Approval applies both this exclusive cut and
the authorized sequence ceilings. Exact deletion records survive recovery
without applying a calendar cutoff to future posts. A previously unseen
post arriving after the question stays visible even if its sequence was
reused. The position is local to the recipient and never crosses the wire.

The two-identity native test in local_delete_recovery_e2e_test.dart
introduces both peers, offsets their application clocks by ten years in
opposite directions, delivers a clear and then another post, stops the
sender, reverses the offsets and restarts the receiver before approval.
Only the original post is deleted. Storage tests also exercise a failed
deletion commit, duplicate delivery, and posts arriving during recovery.
Requests stored by older versions without a cut and the automatic policy
retain legacy handling for late posts.

A separate regression reproduced the loss of a pre-epoch post in an
untouched chat. Both prepared batch insertion and log replay now require
an actual clear before comparing timestamps. An ordinary post and a
batched post with negative timestamps survive reopening.

### Automatic direct clear with a complete sender stream

A regression reproduced a lost post when the peer reused sequence one
with a new id and a clock ten years behind. Automatic direct clears now
record whether every sender slot through the agreed ceiling was accounted
for. In that case the scrubbed ids suffice for that sender. The completeness
check uses a temporary bitmap limited by the actual local log size. An
additional reopen test verifies duplicate slot numbers cannot fill a gap.

An incomplete stream still has the legacy timestamp heuristic for unseen
posts. A reset that reuses a missing slot cannot be distinguished from an
old delayed post by sequence alone. Earlier persisted clear events retain
their old interpretation.

### Disambiguate missing sender positions across installations

New direct posts retain a random UUID nonce and add a 96-bit stream tag
derived from one random seed in the encrypted store, the peer and the
writing device. Text, greetings, file offers and retries keep the same
opaque post id. The corresponding durable clear frame id includes the
stream tag. The clear body still carries only the sequence watermark.
The tag scopes ordering only. Sender authentication remains mandatory.

Automatic clears use the sender stream and sequence for tagged late
posts, including prepared batch writes after reopening the store. A
delayed clear does not scrub posts from another tagged installation.
The receiver's own tagged posts use exact tombstones. A pending question
retains the stream alongside the local consent cut. Locally cleared chats
decline unscoped legacy echoes from the counterpart, without blocking
the authenticated linked-device journal.

Tests deliver a genuine clear before the first post, with a replacement
installation already using the same sequence ten years behind, then a
late original post ten years ahead. Only the replacement survives.
Another test covers cold batch ingestion and clears using the same
sequence on two streams. Old untagged messages cannot supply this
evidence. Restoring a byte-identical backup on the same writer also
restores its stream seed. The tag is not rollback detection.

### Publication and verification topology

A signed ML-KEM record is keyed by identity and instance in the DHT.
It can be replicated after signing. The first storage node need not
be the node serving a later read. Use the same scoped witness protocol
on both sides with independently refreshed evidence. A Linux seed can
also run the witness service with a dedicated signing key. DHT placement
does not by itself authorize a node to decide certificate validity.

### Signed time across Linux, Android and Windows

The Linux x86_64 CLI built from Veil b1d22435 ran three disposable
witnesses with different keys in a Linux VM. The preflight queried the
full set and all three pairs using the native verifier. Swapping two
pinned keys failed verification. Two reachable services still worked
after the first service stopped. One remaining service was insufficient.
A temporary systemd unit also answered a challenge with its provisioned
key and was removed. See [operations](PUBLICATION-TIME-OPERATIONS.md).

Separate arm64 Android and x86_64 Windows probes linked the same
veil-identity revision. On a BlackView, Windows 10 and Windows 11 each
probe queried the witnesses, signed a short-lived standalone identity
document, then requested a fresh interval for verification. The current
document passed. Expired and future documents failed. An explicit local
verification ten years ahead failed as a negative control. The probes
used ADB reverse and SSH forwarding to the test services, without
changing system clocks. The Windows 11 probe ran on Y:. The executable
hashes were checked on the devices and the temporary probes and forwards
were removed. These are native library checks, not full UI runs or tests
of public endpoint reachability. All three signers shared a VM clock.

The macOS native process matrix passed all 14 cases in 7 min 59 s with
the disposable Linux signers. Opposite offsets were applied at cold boot
for each magnitude of 2, 5 and 30 minutes, 1 hour, 1 day, 365 days and
3650 days. Distinct identities exchanged text and delivery receipts,
call signaling and a checksum-verified file. Linked devices synchronized
prior history and new messages, including a restart while the original
counterparty was offline. The call checks do not measure media quality.

### One stalled witness

A loopback test left one connection open without answering. Before the
fix, the two valid replies missed the 1.5 s test deadline while waiting
for the third connection's 3 s timeout. The client now finishes on the
first pair that passes the signature, challenge, overlap and interval
checks. A separate test with incompatible initial readings requires
another reply. A look-ahead window also rejects elapsed time earlier
than the evidence observation.

The Veil identity library passed 481 tests. Eight additional tests in
the dispatcher, session and runtime crates covered incoming ratchet
refresh, delegation proof, listener admission, renewal, mailbox key
rotation, signed feedback, deferred promotion and refusal to publish a
delegated key without a quorum. These local runs followed the 14-case
process matrix above.

### Veil v0.12.1 release check, 2026-12-12

The dependency tag resolves to 13f22c47. Verified seven signed checksum
lists against the published digests of 28 programs. Used the published
ARM64 Linux musl CLI for three temporary witnesses on the same VM and
the macOS CLI and embedded SDK built from that tag for the clients.
All four cold-start process cases at opposite offsets of 120 seconds
and 3650 days passed in 139 seconds. Distinct identities exchanged text,
call signaling and a checksum-verified file. Linked devices synchronized
history across a restart. No system clock was changed.

The ARM64 witness pair and outage tests passed. On x86-64 under QEMU a
quorum CLI invocation exited with signal 11. Five further runs with two
Tokio worker threads passed. The systemd smoke test passed on both
architectures. The published x86-64 musl CLI subsequently passed ten consecutive
runs on a native Linux x86-64 host in a temporary loopback-only network
namespace. Each run checked all three pairs, replacement public keys,
one offline witness and loss of quorum. The QEMU failure remains
unexplained. The transient sandbox exited and the two existing network
services remained active.

The full Flutter run had 14,494 passes, 256 skips and two failures.
After fixing the Android probe version and headless import, both passed
in an 87-test focused rerun including live certificate renewal. The
headless CLI also built and printed its help. A shared VM clock cannot
establish independent production time. Production endpoint validation
and a build with verified public pins are still required.

### Standalone client build

A minimal AOT probe showed that VM-level `-D` values were absent in
the executable from `dart build cli`. The daemon builder now supplies
validated pins through an isolated source copy. Built and ran both CLI
variants on macOS and checked that the exact public test configuration
appeared only in the configured executable. The focused set passed 53
Flutter tests, four Python checks including live ARM64 witness queries,
and Flutter analysis.

### Veil CI follow-up

Three failing tests on the 0.12.1 revision passed locally after test-only
changes in Veil 12f15e6d. The onion scenario first confirms that jumping
wall time forward by 200 seconds does not refresh the circuit. Aging the
monotonic build tick then restores a corrupted descriptor. Five repeat
runs passed. IPC disconnect completed within the deadline in 100 repeat
runs. The deferred startup check now follows both embedded wrappers.
Workspace Clippy passed. The published tag and client pin remain unchanged.

### Restart without a final profile flush

The client now mirrors the native sealed time record to identity storage
at startup and every 30 seconds while running. Unchanged bytes skip the
profile write. A final flush drains any pending write first. An abrupt
exit can still miss a new sample before the next poll. The native verifier
retains its same-OS-boot check and ten-minute maximum age.

The restart case opened a new runtime directory from the profile after
disconnecting all three local witnesses, without a shutdown flush. The
node restored its verified interval. This simulated loss of the flush,
not an Android process kill. The delayed-write test covered overlapping
polls and a newer sample at shutdown. All 36 focused tests passed with
both native libraries loaded. Flutter analysis passed.

### Physical Android force-stop follow-up

A Blackview BV6600Pro running Android 11 passed the abrupt-exit case
with xVeil 1aa200d92, Veil 0.12.1 and hidden-volume 2.8.0 in an isolated
debug package. The APK's stripped arm64 SDK matched the locally built
library byte for byte. The successful run used the test-only 16-bit
routing proof-of-work threshold. The normal debug proof took over eleven
minutes and missed the stand deadline during a USB disconnect. A four-bit
fixture was correctly rejected by the node.

After the encrypted profile contained a live record, ADB force-stopped
the app without disposal. The process exited. All three USB reverse
mappings and Linux witness containers were removed before the next
launch. A new process reopened the same profile in a different runtime
directory and obtained a verified interval. The app classified its
certificate as current with Dart calendar inputs 3650 days behind and
ahead on both launches. The system clock did not change. This covers a
restart within the holdover interval on the same OS boot. It does not
test a reboot or production witness independence. The test package was
uninstalled and its process was absent afterward.

### Post-checkpoint regression pass, 2026-12-13

The first full run had one failure in the Windows audio-track channel
test. Delaying mock registration by 100 ms reproduced a missing clearAll
handler during singleton initialization. Registering the handler first
and draining pending messages passed the delayed probe. With that test
fix, the full macOS Flutter run passed 14,497 tests and skipped 256.

Fourteen of those skipped cases were then run with three isolated
Veil 0.12.1 Linux witnesses and the pinned macOS client libraries.
All fourteen passed in 459 seconds. Each process had a native calendar
offset of opposite sign at 120, 300, 1800, 3600, 86400, 31536000 and
315360000 seconds. Each magnitude passed bidirectional text and call
signaling and file checksum verification for distinct identities, plus
linked-device history and restart. This suite checks call signaling only.
The witness processes and client fleet exited after the suite.

## Per-holder publication and mailbox restart

The macOS process suite with Veil 12f4010b and the separate confirmed
mailbox checkpoint passed all 14 cases in 528 seconds with three Linux
time witnesses. All 91 tracked processes exited. This run covers the
normal authenticated time path. It preceded the transport-only fix.

A separate TCP regression test in Veil starts an existing publisher
without peers, removes its calendar sample, and restarts it with three
disagreeing witnesses and exactly one storage peer. Before the handshake
fix, the identity proof stopped the connection before the first probe.
After the fix the peer retains both delegated key records. A new reader
can resolve the ML-KEM key after the publisher exits. The reader and the
storage peer use their own valid dates. This does not test provisioning a
new portable identity with no authenticated time history.

## Single-response provisioning and first rotation, 2026-12-13

Veil 2a38a3b7 passed 3,568 library tests across session, identity, proto,
DHT, dispatcher and node runtime with 19 ignored. The two TCP holder
cases also passed with test difficulty. One new device received one
authenticated time reply. Its only storage peer retained both child
records after the publisher stopped. A cold reader resolved the mailbox
key. After normal rotation and a second clock outage, the client retained
the confirmed key and could still use the initial decryption seed during
overlap. A corrupted initial marker was rejected.

On macOS, 12 live tests passed using the native library built from this
commit, including both signs of a ten-year skew. The vault bridge and
identity material tests passed 25 cases. The single reply only dates a
fresh master signature. It never authorizes adding a device or validating
someone else's identity. A lone dishonest responder can still cause
failure when another verifier checks the document against its own clock.

The new macOS CLI and embedded library passed all 14 process cases in
488 seconds using the three Linux witnesses. Both distinct identities
and linked devices ran with opposing offsets of 120, 300, 1800, 3600,
86400, 31536000 and 315360000 seconds. The call checks exercise signaling,
not the media path. Test clients and witnesses exited. The additional
feature build passed 482 identity and 480 FFI tests with 11 ignored.

### 2026-12-13 — authenticated service discovery

The previous package contained literal service endpoints and failed the
artifact privacy gate. The new deployment configuration carries a scope
and three transport ID / time verification key pairs. The preflight scans
the routing IDs as well as the complete configuration. The separate
operator verification tool still accepts explicit addresses.

On macOS the native client received six production announcements, selected
the three authenticated providers and passed a fresh time challenge. The
read-only Nostr and Mainline paths each worked independently in a live
probe. In a repeat run Mainline returned no candidates. An empty response
is possible and cannot count as evidence. A subsequent address-free lookup
via the Flutter FFI obtained all three expected routes and returned zero
with both sources disabled. No public addresses are recorded here.

The native renewal suite with omitted unavailable addresses passed 15
cases. It covered hybrid, recovery and phrase-based initial signatures
with one, two and three responders, opposed ten-year offsets, restart,
renewal and refusal during loss of verification evidence. These runs
simulate dates in signed responses. They do not prove availability of a
particular network under TLS certificate errors or UDP filtering.
