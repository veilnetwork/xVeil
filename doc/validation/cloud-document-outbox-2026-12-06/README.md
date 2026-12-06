# Shared document outbox admission and initial delivery

Previously a saturated peer queue could cause `sendCloudDocumentFrame` to
return normally without adding anything. A fragmented document transfer was
also written one row at a time, waiting for the first live attempt of each
row before persisting the next. A storage error could leave only a prefix of
the transfer, and a slow transport could delay the document edit lane.

Changes:
- Commit all fragments in one outbox transaction before attempting delivery.
- Reject queue admission failures and document frames beyond the receiver's
  size limit with explicit errors. Leave accepted rows available for retry.
- Run initial sends in a bounded per-recipient queue. Document operations in
  the production provider return after persistence instead of waiting for
  the network. Cancel queued first attempts when rows are retired.
- Close document admission and join accepted persistence on session exit.
- Preserve the existing wire format and transfer identifiers.

Validation:
- 204 Flutter tests passed, 7 configuration-gated tests skipped, covering
  document replication, storage and app lifecycle, group chunk handling,
  outbox storage, background lanes and localization.
- Four new regression tests verify complete persistence before a held live
  attempt, independent peer progress, atomic refusal, oversized/backlogged
  admission errors, and session shutdown while persistence is in flight.
- Flutter analyzer: no issues.
- Local fixtures only; no release or deployment.

A caller rejected before admission still needs an explicit subsequent
delivery attempt; this change does not add persistent document-layer
reconciliation for those refusals.
