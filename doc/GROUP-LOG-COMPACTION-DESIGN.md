# Group state-log compaction

[Русский](GROUP-LOG-COMPACTION-DESIGN-RU.md)

## Scope

The original G1 vector maps authors to their maximum sequence numbers.
Deleting ordinary chat history would not reduce the number of authors.
[Compaction](../lib/state/group_service_compaction.dart) keeps ordinary
messages, removing exact duplicates and rows for another group. Control
entries with no group ID remain eligible for legacy compatibility.

A missing device document at cold start can temporarily prevent signature
verification. Such a failure alone must not erase a message. The device
group checks preference grants and retired-device exceptions, resolves
verified state among current members and carries unverified messages
through separately. It preserves unknown event bodies so an older client
cannot erase newer event types.

## High-water invariant

- Reaction selection uses verified, materialized reactions. Keep the latest
  per `(author, targetKind, target)` and the highest sequence for each
  author and generation.
- The device log retains state winners and author heads, including heads
  outside the ordinary retention window. Some state needs extra rows,
  including note conflicts, deletion boundaries and predecessors of
  chained identity documents.
- Per-item events have windows of 250 rows and seven days. Mirrors and
  statuses share one pool. Edits, call records and each reaction kind
  have separate pools. This limits replay for devices that were offline.
- Expired private message bodies can be removed separately. Local sequence
  floors prevent reuse after removal. They never authorize skipping unrelated
  earlier rows. Pending storage cleanup survives restart.

The original design aimed for byte-identical high-water vectors and the
same folded state on a new device. Windowing and expiry limit this claim.
The protocol still avoids unsigned remote floors that could suppress
missing rows or reveal activity.

## Triggers

[GroupService](../lib/state/group_service.dart) waits for documents at boot,
then calls `compactStateLogs()` before requesting synchronization. An hourly
pass handles expiry. Device-log saves also schedule compaction, initially
at 400 rows, then with a growth margin above retained state. A rewrite
requires changed row counts or pending cleanup. The debug hook
`/group_compact` exercises the same operation.

## Limits

Local compaction does not implement a signed control-log checkpoint or a
general retention policy for ordinary chats. See the
[group service tests](../test/group_service_test.dart).
