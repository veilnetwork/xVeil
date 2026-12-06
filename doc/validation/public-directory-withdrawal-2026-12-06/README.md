# Restore and withdraw a public directory without losing its state

The public-directory restore previously marked itself started before a
settings read, silently treated malformed metadata as empty, and relied
on callers to start it first. A failed read could leave subsequent
operations editing the wrong snapshot. Withdrawal revoked the link and
only then cleared the persisted pointer; a failure of that clear allowed
the next unlock to republish the obsolete pointer. The cloud screen also
reported unpublish success even when revocation was refused, and could
delete the folder in that state.

Changes:
- Distinguish an absent/explicitly empty setting from malformed or
  unreadable metadata. A failed read is retryable. Direct mutations
  restore their state first; a direct withdrawal does not publish a
  fresh pointer just to withdraw it.
- Stop republishing as soon as withdrawal is requested; confirm a
  persistent withdrawal intent before revoking. If intent persistence
  fails, retain the pending state and retry rather than republishing.
  If final clearing fails, retain the durable intent. Startup resumes
  that intent without republishing; idempotent revocation can finish it.
  Exact setting readback can confirm a lost write acknowledgement.
- Retry pending withdrawals using the service timer; contain and journal
  timer and refresh-setting failures. Production does not interpret an
  unavailable capability service as a successful revocation.
- UI and diagnostic unpublish actions distinguish unresolved withdrawal
  from success. Folder deletion waits for confirmed withdrawal, including
  checking the local stored directory when the directory service is not
  yet available. A retired identity cannot complete a queued delete on
  the new screen.

Validation: 158 tests passed across public directory, cloud UI, capability
service and localization reachability; static analysis clean. Eight new
service tests cover failed restore and direct mutations, malformed
snapshots, direct withdrawal, refused intent, refused clear and restart,
and lost write acknowledgements. Two widget tests verify that an
unconfirmed withdrawal neither claims success nor deletes the folder,
and that a saved published folder is protected before the directory
service becomes available. The existing ordinary-folder delete fixture
now supplies its identity's storage to the local check.

No installed-app changes, native builds, production network actions or
release. Follow-up: publication/replacement itself still needs durable
transition and old-link retirement tracking when the remote publication
succeeds but the local setting write fails, or the old link's revocation
is refused. This cycle is not a change to the wire protocol or a complete
publication transaction redesign.
