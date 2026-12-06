# Recover document publication after durable admission refusal

The atomic outbox transfer alone did not guarantee eventual publication:
if the storage/queue refused a complete transfer before admission, the local
edit remained saved but there was no automatic re-drive. Restarting the
session lost knowledge of the failed fanout.

Changes:
- Persist the pending current-member fanout in the same document generation
  as the local mutation. Keep local intent out of network frames.
- Record accepted recipients using a compact receipt tied to the exact
  on-disk bundle revision. A stale or malformed receipt cannot suppress a
  newer publication; receipt writes do not overwrite the recovery slot.
- Discover pending publication at identity startup, retry only outstanding
  documents on a one-minute timer and cancel the timer on retirement.
- Coalesce edits into the current state, preserving an outstanding invitation
  or snapshot. On uncertain invitation recovery also queue a snapshot so an
  existing replica can merge edits instead of rejecting a same-epoch invite.
- Exclude revoked recipients from current-state retries and recheck accepted
  contact status. An unadmitted root-transition snapshot blocks a later
  compaction and its quiescence prepare until the transition is queued.
- Reject document frames exceeding the document decoder's size bounds.

Validation:
- 210 Flutter tests passed, with 7 configuration-gated cases skipped, across
  document/store, cloud storage UI, background messaging, chunked group
  transfers, outbox, session admission, app and localization.
- 44 document service and store tests passed after the final compaction
  prepare guard. Six new regression cases cover restart and adoption after
  refusal, scheduled retry/retirement, an already adopted invite with a lost
  receipt, partial fanout and revocation, compaction ordering, and exact
  revision receipts without disturbing the preceding generation.
- Flutter analyzer: no issues. Local fixtures only; no release/deployment.

Scope: pending intent is a guarantee of recovery from pre-admission failure,
not a guarantee of peer delivery. The separate one-time revocation notice to
a removed member is still best effort before outbox admission; the retry
mechanism deliberately never sends subsequent current state to that member.
The full-state document protocol's size and root-history limits also remain
separate concerns.
