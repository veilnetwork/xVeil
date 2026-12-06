# Reordered owner state and explicit invitation admission

An ordinary complete owner snapshot or delta could overtake the invitation.
The receiver previously discarded it as an unknown document, so the durable
transport could finish while the recipient later adopted stale contents.
Similarly, a snapshot after a new grant could implicitly reopen an already
withdrawn adopted document before explicit consent.

Changes:
- Store verified owner state for an invited identity in a provisional record.
  It has snapshot-kind storage, no decrypted epoch keys, no actionable UI
  offer and no permission to adopt. This shape is also not mistaken for an
  invitation by older readers.
- Advance pending state monotonically. A delayed offer can activate a newer
  provisional state only for the same continuously granted membership
  interval; an authenticated direct root transition can supply the proof.
  If a newer state closes the old grant and grants access again, hide the
  old actionable offer until the new explicit invitation is received.
- Keep a committed withdrawn replica historical when a newer owner state
  arrives. Update the inert offer rather than installing new epoch keys.
  Treat owner quiescence proposals as state, not evidence of local adoption;
  a non-owner relay cannot implicitly reopen a withdrawn replica either.
- Check the actionable flag at both the service and revision-bound store
  adoption boundary. Preserve provisional/withdrawn records on dismissal.

Validation:
- 229 Flutter tests passed, 7 configuration-gated cases skipped, across
  documents/store, cloud UI, background messaging, group chunks, outbox,
  session admission, app and localization.
- 63 targeted document service and store tests passed. Seven new tests
  cover actual restart with postponed offer, cancellation and later grant
  in both arrival orders, direct compaction, previously withdrawn adopted
  replicas in both arrival orders (including quiescence), and provisional
  storage/adoption validation. Existing post-invite update tests remain.
- Analyzer: no issues. Local fixtures only; no release or deployment.

Scope: continuous membership is proven from the available signed history;
an older offer across missing root transitions is not sufficient evidence
and needs a fresh owner invitation. General multi-member relay convergence,
an adopted replica that missed a whole intervening removal/re-grant interval,
and full-state size limits remain separate concerns.
