# Shared document edit revision and session retirement

The A/B write lane by itself serialized storage writes, not the snapshots
they were computed from. Two service instances over one open storage could
read the same document, compute independent changes, and commit them in
sequence while losing the first change. Closing a service also did not join
its accepted document writes, seal the mutation queue, or release its
network waits.

Changes:
- Attach a local-only fingerprint to the exact bytes of each loaded bundle.
  Every production document save compares the prior revision inside the
  shared store write lane, including explicit absence for creation. A
  conflicting write fails before either slot or the pending marker changes;
  retry reads the new generation. The fingerprint is not persisted or sent.
- Stop mutation admission synchronously on close. Reject queued actions and
  new sends, and join all accepted local writes (including invite and freeze
  updates). Release caller waits on network delivery while the messaging
  transport retains responsibility for its admitted outbox work.
- Discard late results from retired views and prevent new automatic
  quiescence timers after retirement. A persisted freeze for an earlier root
  cannot indefinitely block editing of the current root after interrupted
  cleanup.

Validation:
- 265 passing Flutter tests across shared documents, cloud storage, capability,
  public directory, app, session admission and localization.
- Regression tests hold the first service's read while another service edits
  the same document, verify the stale write cannot overwrite it, and verify
  retry converges. Direct store tests cover stale and absent revision
  conflicts.
- Lifetime tests hold an admitted local write, a precommit read and a network
  send separately; retirement joins the write, refuses the late commit,
  releases delivery wait and rejects queued edits. A prior-root freeze
  recovery test verifies resumed editing.
- Flutter analyzer: no issues.
- Local fixtures only; no release or deployment.
