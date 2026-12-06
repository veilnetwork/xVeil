# File share publication and history-write outcomes

A file share has two durable writes: its local registry record and the
event needed by restoration, archive export and own-device sync. The
second write could return false without being reported. The local share
was already stored, so throwing a generic creation failure would also be
wrong: a retry might create another link for the same file.

Changes:
- Report whether the exact history record was acknowledged by storage,
  separately from successful local publication. The confirmed event
  snapshot only advances after a successful write (or validated startup
  read), never merely because a reconcile installed an in-memory event.
- Serialize file-share listing with mutations so it cannot expose a
  provisional creation or history write. Retry missing local history
  when the user reopens sharing, without creating another endpoint/link.
- The share dialog and copy result explain unconfirmed recovery/sync
  history. The existing local link stays available to copy or revoke.
  The diagnostic create/list responses also carry the status.
- Offline archive reads validate the file-share registry against the event
  history. A locally saved active share missing from the history makes the
  archive section explicitly unavailable, rather than silently omitting
  the link. Other archive sections remain exportable via the existing
  optional-section handling.

Validation: 189 tests passed across service, UI, capability codec, archive
round trips and localization reachability; static analysis clean. A new
service regression gates then refuses the event write after the registry
write. Concurrent listing waits for the outcome; the link remains
unchanged, the archive section reports incomplete history, and retry
records the same link without starting another endpoint. Reopening after
repair confirms the history again. A widget regression verifies separate
copy and history status, including reopening an existing link.

This cycle covers local file-share history publication, not a transactional
redesign of incoming device reconciliation or folder registry refresh.
Pending follow-up: incoming sync currently mutates maps before persistence,
and a storage error in its background reconcile may escape the timer.
Folder listing refresh also needs an explicit durable/publication outcome
when the registry write fails. No native builds, installed-app changes,
network stand runs or releases.
