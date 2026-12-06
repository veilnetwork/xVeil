# Commit cloud capability history before applying reconciliation

Incoming own-device inventory and archive adoption previously updated
the in-memory history, published/retired endpoints, then wrote the file
registry and event history. A refusal could therefore appear applied in
memory but be absent on restart. A timer-triggered persistence exception
could also escape the background reconcile. Unchanged inventory rewrote
both metadata files unnecessarily.

Changes:
- Validate incoming records and stage the folded history. Commit it before
  installing that history or changing live rows/endpoints. A refused write
  leaves the previous confirmed snapshot in place. Exact primary-file
  readback can confirm a lost write acknowledgement.
- If the write outcome remains uncertain, read and compare the old and
  attempted snapshots before any subsequent history write. An unreadable
  or unexpected snapshot cannot be overwritten by guessing.
- Rebuild the derived file registry from committed history even at offline
  startup. Registry-cache failure is retryable and does not undo an
  acknowledged history update. Retry dirty caches, rather than rewriting
  unchanged snapshots on every reconcile.
- Restore folder rows only after the initial sync settles and subscribe
  after local restoration. Known folder withdrawals are applied to the
  local folder host, not just file hosts, including at the history limit.
  Known folder rows also count against the shared active-share budget
  during restoration.
- Contain and journal background reconcile/stream errors and arrange a
  bounded-delay retry; a refused outgoing event post is also retried.
  Direct archive adoption still receives an explicit history-write error.

Validation: 213 passing tests across capability service, folder host,
cloud UI, codec and archive round trips. Seven new local fixture tests
cover history refusal and idempotent retry, committed event with refused
registry cache and offline reopen, uncertain write and prevention of
subsequent overwrite, background retry without a new notification,
folder withdrawal with a refused cache write, known folder withdrawal at
the history limit, and malformed imported record preservation of normal
startup. Repeated new-test run: seven passed. Static analysis clean.

No external network or native stand runs, builds, installed-app changes or
release. Follow-up: local share creation may still expose a provisional
folder row; distinguish an already committed local withdrawal from a
subsequent cache/scrub failure, and review endpoint retirement error
handling. The existing history/slot quotas and overall transport protocol
remain in place.
