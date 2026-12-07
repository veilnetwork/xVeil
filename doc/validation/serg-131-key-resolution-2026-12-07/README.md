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
