# Conversation-scoped edits and deletions

The local edit/delete entry points took only a message ID and looked up its
row by loading each conversation's full display history in succession.
The chat already has the conversation ID. On a large history this repeated
projection and ordering is needless work, particularly in a selected batch.

The edit, local-delete and delete-for-everyone entry points accept an
optional conversation ID. The chat supplies it in all three paths, and
recommendation revocation uses its existing peer argument. When supplied,
the lookup uses the storage composite key and does not fall back to another
conversation. Existing ID-only callers retain their old lookup path.

Recovery of a local deletion uses the same scope. The storage's pending
deletion query now has an exact-key fast path when both IDs are present,
while preserving cursor, limit and mirror-only filter behavior. The
existing durable scrub and publication steps are unchanged.

Validation: real in-memory hidden-volume storage with a counting wrapper
confirmed zero conversation-list and full-history reads for scoped text
edits/deletions and explicit recovery. A separate compatibility check
observed the scans on the legacy path. The targeted regression suite
passed 80 tests with 9 environment-gated native cases skipped; final
scoped-only run passed all 6 tests. Dart static analysis is clean. These
are lookup-work counts, not end-to-end latency measurements; attachment
cleanup and cold-store folding can still require additional work.
No stand instances, dependency changes or release.
