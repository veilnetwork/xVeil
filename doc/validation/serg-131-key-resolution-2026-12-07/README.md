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
