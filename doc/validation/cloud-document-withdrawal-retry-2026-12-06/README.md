# Durable withdrawal admission and consecutive interrupted index writes

The owner used to send a removal snapshot once after committing the ACL. If
the outbox refused admission, the removed member had no durable notice to
receive, even though the owner had already changed the epoch. Reconstructing
the notice later from current state would disclose post-removal metadata.

Changes:
- Archive the exact snapshot ending at the removal and commit a digest-bound
  local reference with the ACL. A local storage refusal before this commit
  does not publish a partial mutation. The stable per-document/recipient
  archive name is reusable and is not overwritten while the current record
  refers to another cut.
- Retry the archived notice through the existing bounded publication retry
  schedule. Recheck the owner, recipient, signature/fold, ending removal,
  current membership and exact archived bytes before admission. Preserve
  pending intent across later edits, compaction and restart. Re-grant removes
  the obsolete intent; a malformed/missing archive cannot cause current
  state to be sent instead. Diagnostic errors are categorized locally.
- Use revision-bound admission receipts for both current-member state and
  withdrawal references, retaining the prior recovery generation. Retire
  unreferenced archives after the next confirmed document commit.
- If a subsequent index failure leaves the exact new document committed and
  discoverable, report the commit rather than a false mutation failure.
  Protect the previous discoverable orphan by publishing it to the index
  before reusing either document or invitation pending marker. Retire old
  member hosts after an uncertain ACL write as well as after a successful one.

Validation:
- 222 Flutter tests passed, 7 configuration-gated cases skipped: documents,
  storage, cloud UI, background queues, group chunks, outbox, session, app
  and localization.
- Six new regression cases plus extended partial-fanout assertions verify
  exact withdrawal bytes after edits/compaction/restart, receipt cleanup,
  re-grant, damaged archive refusal, archive/pointer refusal, post-commit
  index failure, and consecutive interrupted document/invite index writes.
- 56 document service and store tests passed in the targeted run.
- Analyzer: no issues. Local fixtures; no release or deployment.

Scope: notification retry guarantees recovery of an admitted local intent,
not peer delivery. Former contacts must be accepted again before retry;
archives remain bounded by the existing storage and frame size limits.
Very large full-state documents and skipped root histories still need
separate work. A process crash before document publication may leave a stable
per-recipient staged archive; a later attempt for that recipient replaces it.
