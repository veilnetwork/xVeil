# Interrupted document grants and preservation of local history

An adopted member could miss a removal and then merge a full snapshot after
re-grant, implicitly reopening the new epoch. An owner withdrawal that
closed an unsent local edit could also fail the normal merge and leave the
old role editable. Re-adopting a grant then risked replacing local history
without a separate destructive-choice confirmation.

Changes:
- Preserve a complete owner state proving the closed grant in the inert
  pending record when the current adopted branch cannot be merged or the
  later membership interval requires explicit adoption. No new epoch keys
  are opened. Use that record as a durable fence for the historical copy;
  dismissing a newer offer cannot restore the previous editing grant.
- Apply the fence to note/collection state, local mutations, publication
  retries and member-content host/download admission. Retire the previous
  host at pending-state change; active downloads check the grant generation
  before additional network/store callbacks. Existing local data remains
  readable. Comparison of both committed and pending revisions occurs in
  the shared storage lane before a non-owner mutation publishes.
- Compare known operation frontiers before replacing an adopted document.
  When local operations are missing, offer a localized explicit replacement
  decision bound to the exact two revisions. Cancelling preserves data;
  changing either version invalidates an earlier confirmation. Do not carry
  the old branch's pre-admission intents into the new grant.
- Recheck editing permission when a remote update arrives during a dirty
  note. Preserve its controller and causal base, stop editing/saving after
  confirmed access loss, and allow recovery from transient read failures.

Validation:
- 234 Flutter tests passed with 7 configuration-gated cases skipped across
  documents/store, cloud UI, outbox/background/group chunks, app/session,
  and localization.
- Five new tests cover missed removal/re-grant, restart and dismissal,
  preserved divergent withdrawal, concurrent pending revision versus edit,
  exact replacement consent and stale consent refusal, dirty editor draft,
  and the localized confirm/cancel UI.
- Existing member-content hosting and download tests passed. The new
  generation guard is not a full independent multi-device network test.
- Analyzer: no issues. Local fixtures; no release/deployment.

Scope: signed history must prove membership interruption, or a newer
explicit offer must establish the new membership. Skipped root histories
and general multi-member relay convergence remain separate work. Already
admitted previous-epoch transport rows remain subject to ordinary durable
delivery and owner epoch validation; the fence stops new stale publications.
