# Reordered owner document roots — 2026-12-06

A valid owner snapshot for generation 2 can arrive before generation 1
through ordinary delayed/retried delivery. The existing receiver correctly
rejected the skipped root, but the transport handler acknowledged every
non-throwing ingest, so the sender could retire that snapshot permanently.
The same issue affected an inert pending invitation and a direct transition
received before its earlier epoch update or transition snapshot.

The transport handler now distinguishes terminal ingest outcomes from
complete owner snapshots/deltas awaiting their predecessor. Such frames
continue to use the existing durable retry path. They do not mutate the
replica until the normal exact-predecessor and known-history checks succeed.
Invalid inputs remain terminal and storage exceptions remain retryable.
The immutable document-lineage predicate is shared with the original
transition validation, not substituted for ancestry or author verification.

Three regression cases exercise the transport-facing result and resulting
stored state: generation 2 before generation 1 for both an adopted document
and pending invitation; and a direct root transition before an earlier
membership epoch update. The first cases also exercise a delta arriving
before the transition snapshot, then normal convergence after redelivery.
The isolated group/document/transport/widget suite passed 251 tests, with
seven optional native cases skipped. Static analysis passed.

An indefinitely missing predecessor is not fabricated or bypassed. This
change covers the ordinary reordering of valid deliveries, not recovery of
history that no sender retains.

## Integrated qualification

Applied after the full regression finished on parent commit
`39951e5529a113ac5c95a5a62aa84a72526da696` (13,717 passes, 224 gated
skips, zero failures). The integrated group/document/transport/widget,
bundled-seeds and native document-crypto suite passed all 343 tests with
the pinned libraries. Full library and changed-test analysis reported
no issues. The parallel mixed-identity native scenario is described in
the [stability validation](../stability-regression-2026-12-06/README.md).
