# Pending invitation ordering and withdrawal

The receiver used to drop owner updates if a document had not been adopted.
An already delivered withdrawal could therefore leave an obsolete invitation
actionable, and an earlier invitation could overwrite a more recent pending
offer. The adoption path also compared only the committed document revision,
not the pending invitation that supplied its state.

Changes:
- Merge subsequent owner updates into an existing inert invitation; never
  open epoch keys or materialize a document until explicit adoption.
- Retain an owner-signed withdrawal as a hidden pending-state high-water
  mark, even when it overtakes the original invitation. An old offer cannot
  recreate it after restart; an explicit later grant can supersede it.
- Preserve the known signed control prefix on same-root advancement and
  reject older epochs/generations. Recheck adopted state before replacing it.
- Compare the exact pending revision on replacement, dismissal and adoption.
  The adoption precondition runs inside the same storage write lane as the
  document commit. Retire only the specific committed invitation; a cleanup
  failure neither undoes a committed adoption nor displays its stale offer.

Validation:
- 216 Flutter tests passed, 7 configuration-gated cases skipped. Suites cover
  document/store, cloud UI, group chunks, background messaging, outbox,
  session admission, app and localization.
- After the final adoption guard, all 50 document service and store tests
  passed. Six new tests cover later edits and stale offers, both arrival
  orders of a withdrawal, actual storage restart and re-grant, concurrent
  withdrawal during adoption, stale store revisions, and post-commit
  cleanup refusal.
- Analyzer: no issues. Local fixtures only; no release/deployment.

Scope: this addresses resolution of received initial invitations. It does
not guarantee sender-side retry of a one-time withdrawal refused before
outbox admission. A regular owner update that precedes the initial invite
and still lists the recipient remains non-actionable and is not stored by
this change. The handling of re-grant updates alongside a previously
adopted document and very large frames remains separate work.
