# Chat mutation feedback and modal ownership

The message edit and delete UI assumed the awaited operation would complete
without an exception, and a selected deletion batch cleared its selection
regardless of the actual local rows. A storage refusal or a lost reply
after a commit could therefore leave an unhandled error, hide the partial
result, or require the user to discover which rows were still present.

The edit and deletion confirmations now retain their originating chat
and identity lease. A retired dialog removes itself and a batch does not
start another mutation after retirement. Concurrent edit/delete actions
are disabled while one such action is active.

Deletion catches per-item failures, verifies local presence by the scoped
message key, and continues the remainder. Rows actually gone are removed
from the selection, while the UI reports incomplete deletion, including
cleanup/publication failure after local removal. The history is refreshed
on incomplete results. Successful history snapshots also prune stale
selection IDs and actions are unavailable while the snapshot is unknown.
Edit failures and unconfirmed edits refresh the actual row and present
an explicit notice rather than an unhandled async failure.

Validation: all 111 focused tests passed (chat UI, identity switching,
scoped mutation, forwarding, deletion recovery, mirrored commits,
concurrent edits, acknowledgement and localization). The new widget
tests use real in-memory storage with controlled before/after-commit
failures, verify a partial deletion and retry, an externally removed
selected row, successful and failed edits, and closure of an edit dialog
when its storage is retired. Static analysis is clean.
No release, stand or native dependency changes.
